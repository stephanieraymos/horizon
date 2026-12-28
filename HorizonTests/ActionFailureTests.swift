import XCTest
import os
@testable import Horizon

/// horizon#2: a failed or refused write is reported and tells its editor to stay
/// open. Requests are answered by `RequestStub`; nothing reaches the network.
@MainActor
final class ActionFailureTests: XCTestCase {
    private var shown: [String] = []
    private var originalPresenter: (@MainActor @Sendable (String) -> Void)?
    private let family = UUID(), trip = UUID()

    private nonisolated static let refusal = #"{"code":"42501","message":"new row violates row-level security policy"}"#

    override func setUp() async throws {
        originalPresenter = ActionErrors.shared.presenter
        ActionErrors.shared.presenter = { [weak self] in self?.shown.append($0) }
    }

    override func tearDown() async throws {
        RequestStub.handler = nil
        if let originalPresenter { ActionErrors.shared.presenter = originalPresenter }
        ActionErrors.shared.clear()
        shown = []
    }

    /// Every write is rejected by the server.
    private func rejectAll() {
        RequestStub.handler = { _ in (403, Self.refusal) }
    }

    /// RLS filtering a write out: success, zero rows.
    private func answerNoRows() {
        RequestStub.handler = { _ in (200, "[]") }
    }

    private func assertReported(_ action: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(shown.contains { $0.hasPrefix("Couldn't \(action)") },
                      "expected a \"Couldn't \(action)\" report, got \(shown)", file: file, line: line)
        shown = []
    }

    private func guest() -> TripAttendee {
        TripAttendee(id: UUID(), tripID: trip, familyID: family, memberID: nil, name: "Guest")
    }

    func testRSVPAndRemoveReportARejectedWrite() async {
        let store = AttendeesStore()
        let a = guest()
        store.attendees = [a]
        rejectAll()
        await store.setStatus(a, .going)
        assertReported("update the RSVP")
        await store.remove(a)
        assertReported("remove the guest")
        XCTAssertEqual(store.attendees, [a], "nothing changes on screen")
    }

    func testRSVPAndRemoveReportAFilteredOutWrite() async {
        let store = AttendeesStore()
        let a = guest()
        store.attendees = [a]
        answerNoRows()
        await store.setStatus(a, .going)
        assertReported("update the RSVP")
        await store.remove(a)
        assertReported("remove the guest")
        XCTAssertEqual(store.attendees, [a])
    }

    func testPlanArchiveAndDeleteTreatZeroRowsAsFailure() async {
        let store = TripsStore()
        let plan = Trip(familyID: family, name: "Plan")
        answerNoRows()
        let archived = await store.setArchived(plan, true)
        XCTAssertFalse(archived)
        XCTAssertEqual(shown.count, 1)
        let deleted = await store.delete(plan)
        XCTAssertFalse(deleted)
        XCTAssertEqual(shown.count, 2)
    }

    func testCountdownSaveAndDeleteFail() async {
        let store = EventsStore()
        rejectAll()
        let saved = await store.upsert(id: nil, familyID: family, title: "Day", eventType: nil,
                                       eventDate: Date(), eventTime: nil, isAnnual: false,
                                       description: nil, emoji: nil, members: nil, createdBy: nil)
        XCTAssertFalse(saved)
        assertReported("save the countdown")
        answerNoRows()
        let deleted = await store.delete(FamilyEvent(id: UUID(), familyID: family, title: "Day",
                                                     eventDate: Date()))
        XCTAssertFalse(deleted)
        assertReported("delete the countdown")
    }

    func testReservationAndActivityEditorsAreToldToStayOpen() async {
        let store = TripDetailStore(tripID: trip)
        rejectAll()
        let reservation = await store.saveReservation(
            Reservation(familyID: family, tripID: trip, type: .flight))
        XCTAssertFalse(reservation)
        assertReported("save the reservation")
        let activity = await store.upsertActivity(ItineraryActivity(title: "Museum"),
                                                  onDate: Date(), fromDayID: nil)
        XCTAssertFalse(activity)
        assertReported("update the itinerary")
    }

    func testApplyingATemplateReportsFailureAsNil() async {
        let store = TripDetailStore(tripID: trip)
        rejectAll()
        let added = await store.applyTemplate(items: [PackingTemplateItem(templateID: UUID(), item: "Socks")], to: [UUID()])
        XCTAssertNil(added)
        XCTAssertFalse(shown.isEmpty)
    }

    func testNoteAndTravelDocumentSavesFail() async {
        rejectAll()
        let note = await TravelNotesStore().save(TravelNote(familyID: family, title: "Tips"))
        XCTAssertFalse(note)
        assertReported("save the note")
        let profile = await TravelerProfilesStore().save(
            TravelerProfile(familyID: family, memberID: UUID()))
        XCTAssertFalse(profile)
        assertReported("save the travel documents")
    }

    func testTemplateItemAddFails() async {
        rejectAll()
        let added = await PackingTemplatesStore().addItem(templateID: UUID(), item: "Socks", category: nil)
        XCTAssertFalse(added)
        assertReported("add the item")
    }

    /// The items failing must not leave an empty template for the retry to duplicate.
    func testTemplateFromPackingRemovesTheEmptyTemplate() async {
        let id = UUID()
        let template = #"{"id":"\#(id.uuidString)","family_id":"\#(family.uuidString)","name":"Beach","icon":"bag"}"#
        let deletes = OSAllocatedUnfairLock(initialState: 0)
        RequestStub.handler = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "DELETE" {
                deletes.withLock { $0 += 1 }
                return (200, #"[{"id":"\#(id.uuidString)"}]"#)
            }
            if path.hasSuffix("fam_packing_templates") { return (201, template) }
            return (403, Self.refusal)
        }
        let store = PackingTemplatesStore()
        let made = await store.createTemplate(
            fromPacking: [PackingItem(tripID: trip, memberID: nil, item: "Socks")],
            familyID: family, name: "Beach", icon: "bag", createdBy: nil)
        XCTAssertNil(made)
        XCTAssertEqual(deletes.withLock { $0 }, 1)
        XCTAssertTrue(store.templates.isEmpty)
        assertReported("save the template")
    }

    /// horizon#2: a delete RLS filters out (2xx, zero rows) deleted nothing, so it
    /// is reported and the row stays on screen.
    func testAFilteredOutDeleteIsReportedAndKeepsTheRow() async {
        let store = TravelNotesStore()
        let note = TravelNote(familyID: family, title: "Tips")
        store.notes = [note]
        answerNoRows()
        await store.delete(note)
        assertReported("delete the note")
        XCTAssertEqual(store.notes.map(\.id), [note.id])

        RequestStub.handler = { _ in (200, #"[{"id":"\#(note.id.uuidString)"}]"#) }
        await store.delete(note)
        XCTAssertTrue(store.notes.isEmpty, "a delete that returns its row succeeded")
        XCTAssertTrue(shown.isEmpty)
    }

    /// horizon#2: a cleanup delete RLS refuses (2xx, zero rows) did not remove the
    /// template, so the list must keep showing it.
    func testARefusedCleanupKeepsTheTemplateListed() async {
        let id = UUID()
        let template = #"{"id":"\#(id.uuidString)","family_id":"\#(family.uuidString)","name":"Beach","icon":"bag"}"#
        RequestStub.handler = { request in
            if request.httpMethod == "DELETE" { return (200, "[]") }
            if (request.url?.path ?? "").hasSuffix("fam_packing_templates") { return (201, template) }
            return (403, Self.refusal)
        }
        let store = PackingTemplatesStore()
        _ = await store.createTemplate(
            fromPacking: [PackingItem(tripID: trip, memberID: nil, item: "Socks")],
            familyID: family, name: "Beach", icon: "bag", createdBy: nil)
        XCTAssertEqual(store.templates.map(\.id), [id])
    }

    func testPhotosThatDoNotUploadAreHandedBack() async {
        let payloads = [Data([1, 2, 3])]
        let left = await MoodBoardStore()
            .addPhotos(payloads, tag: nil, caption: nil, familyID: family, addedBy: nil)
        XCTAssertEqual(left, payloads)
        assertReported("upload the photos")
    }
}
