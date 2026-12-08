import XCTest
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
}
