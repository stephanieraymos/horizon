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
        XCTAssertFalse(continuity.present(.event(existing: nil)), "still animating away")
        continuity.editorDidDismiss()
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

    // MARK: review fixes (2026-12-09)

    /// A foldSafeSheet clears its own item before handing the sheet over, so a
    /// refusal would lose it: it is queued and shown once the sheet ahead closes.
    func testASheetRequestedWhileAnotherIsUpIsQueuedNotDropped() {
        let continuity = ShellContinuity()
        var order: [String] = []
        continuity.enqueue(ShellEditor(kind: .view { AnyView(Text("Paste")) },
                                       onDismiss: { order.append("paste closed") }))
        let paste = continuity.editor?.id
        continuity.enqueue(ShellEditor(kind: .view { AnyView(Text("Review")) }))
        XCTAssertEqual(continuity.editor?.id, paste, "the open sheet is not replaced")
        XCTAssertEqual(continuity.pending.count, 1)

        continuity.editor = nil          // the paste sheet starts closing
        XCTAssertNil(continuity.editor, "nothing opens while it is still animating away")
        continuity.editorDidDismiss()    // ...and has gone
        XCTAssertEqual(order, ["paste closed"])
        XCTAssertNotNil(continuity.editor, "the queued review opens next")
        XCTAssertNotEqual(continuity.editor?.id, paste)
        XCTAssertTrue(continuity.pending.isEmpty)
    }

    func testOnlyTheOwningPlanSeesItsEditorClose() {
        let continuity = ShellContinuity()
        let trip = Trip(familyID: UUID(), name: "Maui")
        continuity.present(.editTrip(trip), tripID: trip.id)
        continuity.editor = nil
        continuity.editorDidDismiss()
        XCTAssertEqual(continuity.lastDismissedTripID, trip.id)

        continuity.present(.event(existing: nil))
        continuity.editor = nil
        continuity.editorDidDismiss()
        XCTAssertNil(continuity.lastDismissedTripID, "a countdown editor belongs to no plan")
    }

    func testAnAccountChangeClearsEverythingTheShellHeld() {
        let continuity = ShellContinuity()
        let trip = Trip(familyID: UUID(), name: "Maui")
        continuity.present(.editTrip(trip))
        continuity.enqueue(ShellEditor(kind: .event(existing: nil)))
        continuity.pushedTrip(in: .home).wrappedValue = trip
        continuity.showsAllCountdowns(in: .countdowns).wrappedValue = true
        continuity.nestedTrip(in: .countdowns).wrappedValue = trip
        let note = TravelNote(familyID: UUID())
        continuity.setOpenNote(note)
        continuity.noteDraft = NoteDraft(note: note, blocks: [], tagsText: "")
        continuity.openTrip = trip
        continuity.showsNotes = true

        continuity.resetForAccountChange()
        XCTAssertNil(continuity.editor)
        XCTAssertTrue(continuity.pending.isEmpty)
        XCTAssertTrue(continuity.pushes.isEmpty)
        XCTAssertTrue(continuity.nestedPushes.isEmpty)
        XCTAssertNil(continuity.noteDraft)
        XCTAssertNil(continuity.openNote)
        XCTAssertNil(continuity.openTrip)
        XCTAssertFalse(continuity.showsNotes)
        XCTAssertTrue(continuity.present(.event(existing: nil)), "the next account can open an editor at once")
    }

    // MARK: stale state and mismatched dismissals (2026-12-09)

    /// The shell unmounted while its sheet was closing, so onDismiss never came.
    /// Within the animation window present still refuses; past it, it recovers.
    func testALostDismissalIsRecoveredOnceItIsStale() {
        let continuity = ShellContinuity()
        var clock = Date(timeIntervalSince1970: 1_000)
        continuity.now = { clock }
        let trip = Trip(familyID: UUID(), name: "Maui")
        continuity.present(.editTrip(trip), tripID: trip.id)
        continuity.editor = nil // closing; its onDismiss is never delivered

        clock += 0.5
        XCTAssertFalse(continuity.present(.event(existing: nil)), "still inside the close animation")
        clock += ShellContinuity.staleAfter
        XCTAssertTrue(continuity.present(.event(existing: nil)), "a lost onDismiss must not block editors forever")
        XCTAssertEqual(continuity.lastDismissedTripID, trip.id, "the lost dismissal still counts for its plan")
        XCTAssertEqual(continuity.editorDismissals, 1)
    }

    func testAShellAppearingAfterALostDismissalOpensWhatQueued() {
        let continuity = ShellContinuity()
        var clock = Date(timeIntervalSince1970: 1_000)
        continuity.now = { clock }
        continuity.present(.event(existing: nil))
        continuity.enqueue(ShellEditor(kind: .view { AnyView(Text("Queued")) }))
        continuity.editor = nil

        continuity.shellDidAppear() // a fold mid-close: too early, nothing opens
        XCTAssertNil(continuity.editor)
        XCTAssertEqual(continuity.pending.count, 1)

        clock += ShellContinuity.staleAfter + 1
        continuity.shellDidAppear()
        guard case .view? = continuity.editor?.kind else { return XCTFail("the queued sheet should open") }
        XCTAssertTrue(continuity.pending.isEmpty)
    }

    /// The old account's sheet finishes closing after the reset, while the new
    /// account already has an editor up: that dismissal must change nothing.
    func testALateDismissalFromBeforeAnAccountChangeIsIgnored() {
        let continuity = ShellContinuity()
        let oldGeneration = continuity.generation
        var closed = 0
        continuity.present(ShellEditor(kind: .event(existing: nil), onDismiss: { closed += 1 }))
        continuity.resetForAccountChange()

        XCTAssertTrue(continuity.present(.event(existing: nil)))
        let newEditor = continuity.editor?.id
        continuity.editor = nil // the new editor is closing
        continuity.editorDidDismiss(generation: oldGeneration) // the old sheet's late onDismiss
        XCTAssertEqual(closed, 0, "the old account's hand-off must not run")
        XCTAssertEqual(continuity.editorDismissals, 0)
        XCTAssertFalse(continuity.present(.event(existing: nil)),
                       "the new editor is still closing; the stale dismissal must not free the sheet")

        continuity.editorDidDismiss(generation: continuity.generation)
        XCTAssertEqual(continuity.editorDismissals, 1)
        XCTAssertTrue(continuity.present(.event(existing: nil)))
        XCTAssertNotEqual(continuity.editor?.id, newEditor)
    }

    func testADismissalThatMatchesNothingClosingIsIgnored() {
        let continuity = ShellContinuity()
        continuity.editorDidDismiss() // nothing was ever shown
        XCTAssertEqual(continuity.editorDismissals, 0)

        continuity.present(.event(existing: nil))
        let up = continuity.editor?.id
        continuity.editorDidDismiss() // the editor is still on screen
        XCTAssertEqual(continuity.editor?.id, up)
        XCTAssertEqual(continuity.editorDismissals, 0)
        XCTAssertFalse(continuity.present(.event(existing: nil)), "the open editor is still protected")
    }
}
