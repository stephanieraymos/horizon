import XCTest
import SwiftUI
@testable import Horizon

/// horizon#9: an editor opened inside a tab is held by `ShellContinuity` and
/// presented by `MainTabView`, above the shell a fold replaces. These pin the
/// model half; the fold itself was checked on the iPhone Duo simulator.
@MainActor
final class ShellContinuityTests: XCTestCase {
    func testAnOpenEditorIsNotReplacedByASecondRequest() {
        let continuity = ShellContinuity()
        let trip = Trip(familyID: UUID(), name: "Maui")
        XCTAssertTrue(continuity.present(.editTrip(trip)))
        let first = continuity.editor?.id

        XCTAssertFalse(continuity.present(.event(existing: nil)))
        XCTAssertEqual(continuity.editor?.id, first, "a second request must not discard the draft on screen")
        guard case .editTrip(let held)? = continuity.editor?.kind else {
            return XCTFail("the first editor should still be held")
        }
        XCTAssertEqual(held.id, trip.id)
    }

    func testTheEditorKeepsItsIdentityUntilDismissed() {
        let continuity = ShellContinuity()
        continuity.present(.event(existing: nil, prefillTitle: "Anniversary"))
        let id = continuity.editor?.id
        // A shell swap re-renders MainTabView and both shells; nothing in it
        // writes `editor`, so the sheet's identity (and the editor's @State) holds.
        continuity.openTrip = Trip(familyID: UUID(), name: "Elsewhere")
        continuity.showsNotes = true
        XCTAssertEqual(continuity.editor?.id, id)

        continuity.editor = nil // the sheet's dismissal
        XCTAssertTrue(continuity.present(.event(existing: nil)))
        XCTAssertNotEqual(continuity.editor?.id, id, "a new request is a new sheet")
    }

    func testANewPlanIsBuiltForTheFamilyOnceKnown() {
        let familyID = UUID()
        let editor = ShellEditor(kind: .newTrip { Trip(familyID: $0, name: "", kind: .party) })
        guard case .newTrip(let make) = editor.kind else { return XCTFail() }
        let trip = make(familyID)
        XCTAssertEqual(trip.familyID, familyID)
        XCTAssertEqual(trip.kind, .party)
    }

    /// A tab root's push lives here so a fold pushes it again; the two
    /// destinations share one slot, and popping one never pops the other.
    func testPushesAreKeptPerTabAndClearOnlyTheirOwnKind() {
        let continuity = ShellContinuity()
        let trip = Trip(familyID: UUID(), name: "Maui")
        let dinner = FamilyEvent(id: UUID(), familyID: UUID(), title: "Dinner", eventDate: Date())

        continuity.pushedTrip(in: .home).wrappedValue = trip
        continuity.pushedCountdown(in: .countdowns).wrappedValue = .countdown(dinner)
        XCTAssertEqual(continuity.pushedTrip(in: .home).wrappedValue?.id, trip.id)
        XCTAssertNil(continuity.pushedCountdown(in: .home).wrappedValue)
        XCTAssertEqual(continuity.pushedCountdown(in: .countdowns).wrappedValue, .countdown(dinner))

        // A stale nil from the other destination must not pop the trip.
        continuity.pushedCountdown(in: .home).wrappedValue = nil
        XCTAssertEqual(continuity.pushedTrip(in: .home).wrappedValue?.id, trip.id)

        continuity.pushedTrip(in: .home).wrappedValue = nil
        XCTAssertNil(continuity.pushes[.home])
        XCTAssertNotNil(continuity.pushes[.countdowns])
    }

    func testDismissingTheRootEditorIsCounted() {
        let continuity = ShellContinuity()
        continuity.present(.event(existing: nil))
        continuity.editor = nil
        continuity.editorDidDismiss()
        XCTAssertEqual(continuity.editorDismissals, 1)
    }

    // MARK: horizon#9 remaining surfaces

    func testAnyLocalSheetCanBeHeldAboveTheShellButNotOverAnOpenEditor() {
        let continuity = ShellContinuity()
        XCTAssertTrue(continuity.present(.view { AnyView(Text("Packing item")) }))
        guard case .view? = continuity.editor?.kind else { return XCTFail("the sheet should be held") }
        let first = continuity.editor?.id
        XCTAssertFalse(continuity.present(.view { AnyView(Text("Second")) }))
        XCTAssertEqual(continuity.editor?.id, first)
    }

    func testSeeAllKeepsItsOwnPushAndPoppingItPopsWhatItOpened() {
        let continuity = ShellContinuity()
        continuity.showsAllCountdowns(in: .home).wrappedValue = true
        XCTAssertEqual(continuity.pushes[.home], .allCountdowns)
        let trip = Trip(familyID: UUID(), name: "Maui")
        continuity.nestedTrip(in: .home).wrappedValue = trip
        XCTAssertEqual(continuity.nestedTrip(in: .home).wrappedValue?.id, trip.id)
        XCTAssertNil(continuity.pushedTrip(in: .home).wrappedValue, "the nested push is not Home's own")
        XCTAssertTrue(continuity.showsAllCountdowns(in: .home).wrappedValue)

        continuity.nestedTrip(in: .home).wrappedValue = nil // back from the plan
        XCTAssertNil(continuity.nestedPushes[.home])
        XCTAssertEqual(continuity.pushes[.home], .allCountdowns)

        continuity.nestedTrip(in: .home).wrappedValue = trip
        continuity.showsAllCountdowns(in: .home).wrappedValue = false // back from See all
        XCTAssertNil(continuity.pushes[.home])
        XCTAssertNil(continuity.nestedPushes[.home])
    }

    func testASidebarTapClearsBothLevels() {
        let continuity = ShellContinuity()
        continuity.showsAllCountdowns(in: .home).wrappedValue = true
        continuity.nestedTrip(in: .home).wrappedValue = Trip(familyID: UUID(), name: "Maui")
        continuity.clearPushes(in: .home)
        XCTAssertNil(continuity.pushes[.home])
        XCTAssertNil(continuity.nestedPushes[.home])
    }

    func testANoteDraftIsRestoredOnlyForItsNoteAndDroppedWhenAnotherOpens() {
        let continuity = ShellContinuity()
        let familyID = UUID()
        let note = TravelNote(familyID: familyID)
        continuity.setOpenNote(note)
        var edited = note
        edited.title = "Never stop in San Fernando"
        continuity.noteDraft = NoteDraft(note: edited, blocks: [], tagsText: "roadtrip")

        XCTAssertEqual(continuity.noteDraft(for: note.id)?.note.title, "Never stop in San Fernando")
        XCTAssertNil(continuity.noteDraft(for: UUID()))

        continuity.setOpenNote(note) // the same note again (a fold rebuilding the editor)
        XCTAssertNotNil(continuity.noteDraft(for: note.id))

        continuity.setOpenNote(TravelNote(familyID: familyID))
        XCTAssertNil(continuity.noteDraft, "another note's editor starts clean")
    }
}
