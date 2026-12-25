import XCTest
import Supabase
@testable import Horizon

/// horizon#36: the trip editor keeps fam_trip_attendees in step with the traveller list.
@MainActor
final class TravellerRowSyncTests: XCTestCase {
    private let fam = UUID(), tripID = UUID()
    private let ann = UUID(), bob = UUID()

    private func resolve(_ name: String) -> UUID? {
        switch TravellerRowSync.key(name) {
        case "ann": return ann
        case "bob": return bob
        default: return nil   // unknown or ambiguous
        }
    }

    private func row(member: UUID? = nil, name: String? = nil, _ status: RSVPStatus = .going) -> TripAttendee {
        TripAttendee(id: UUID(), tripID: tripID, familyID: fam, memberID: member, name: name, status: status)
    }

    private func plan(_ o: [String], _ n: [String], _ rows: [TripAttendee], partyToTrip: Bool = false) -> TravellerRowSync.Plan {
        TravellerRowSync.plan(original: o, new: n, rows: rows, partyToTrip: partyToTrip, resolve: resolve)
    }

    // MARK: Plan

    func testAddedRosterPersonWithNoRowIsOneInsert() {
        XCTAssertEqual(plan([], ["Ann"], []).inserts, [ann])
    }

    func testAddedPersonWithDeclinedRowIsFlippedNotInserted() {
        let r = row(member: ann, .declined)
        let p = plan([], ["Ann"], [r])
        XCTAssertEqual(p.toGoing, [r.id]); XCTAssertTrue(p.inserts.isEmpty)
    }

    func testAddedPersonWithNonDeclinedRowDoesNothing() {
        for s in [RSVPStatus.going, .maybe, .invited] {
            XCTAssertTrue(plan([], ["Ann"], [row(member: ann, s)]).isEmpty, "\(s)")
        }
        // A non-declined row wins over a declined one.
        XCTAssertTrue(plan([], ["Ann"], [row(member: ann, .declined), row(member: ann, .going)]).isEmpty)
    }

    func testRemovedPersonLosesEveryMatchingRow() {
        let a = row(member: ann), b = row(name: " ANN "), c = row(member: ann, .declined), other = row(member: bob)
        XCTAssertEqual(Set(plan(["Ann", "Bob"], ["Bob"], [a, b, c, other]).deletes), [a.id, b.id, c.id])
    }

    func testUnresolvedOrAmbiguousNameNeverInserts() {
        XCTAssertTrue(plan([], ["Guest Gary"], []).isEmpty)
        XCTAssertTrue(plan([], ["Ann"], [row(name: "Someone")]).inserts == [ann])
    }

    func testUnchangedNamesAreUntouchedEvenWithDeclinedRows() {
        let declined = row(member: ann, .declined)
        XCTAssertTrue(plan(["Ann"], ["Ann", "ann "], [declined]).isEmpty)
    }

    func testNamesMatchTrimmedAndCaseInsensitive() {
        let r = row(name: "  bOb ")
        XCTAssertEqual(plan(["Bob"], [], [r]).deletes, [r.id])
        XCTAssertEqual(plan([], ["  BOB"], []).inserts, [bob])
    }

    func testSecondRunIsEmpty() {
        var rows = [row(member: bob), row(name: "ann", .declined), row(member: bob, .declined)]
        let first = plan(["Bob"], ["Ann"], rows)
        XCTAssertFalse(first.isEmpty)
        rows.removeAll { first.deletes.contains($0.id) }
        rows = rows.map { r in var r = r; if first.toGoing.contains(r.id) { r.status = .going }; return r }
        for m in first.inserts { rows.append(row(member: m)) }
        XCTAssertTrue(plan(["Bob"], ["Ann"], rows).isEmpty)
    }

    func testPartyToTripRemovesGuestsWhoAreNotPicked() {
        let kept = row(member: ann), gone = row(member: bob), goneName = row(name: "Cy"), declined = row(member: bob, .declined)
        let p = plan([], ["Ann"], [kept, gone, goneName, declined], partyToTrip: true)
        XCTAssertEqual(Set(p.deletes), [gone.id, goneName.id])
        XCTAssertFalse(p.deletes.contains(declined.id))
        XCTAssertFalse(p.deletes.contains(kept.id))
        // Not a conversion: nothing is swept.
        XCTAssertTrue(plan([], ["Ann"], [kept, gone]).deletes.isEmpty)
    }

    // MARK: Merge

    func testMergeKeepsServerOnlyNamesAndDropsOnlyWhatSheRemoved() {
        let merged = TravellerRowSync.mergedTravellers(server: ["Ann", "Cy", "Dee"], original: ["Ann", "Bob"], new: ["Bob", "Eve"])
        XCTAssertEqual(merged, ["Cy", "Dee", "Eve"])
    }

    func testMergeDoesNotDuplicateAnAddedNameTheServerAlreadyHas() {
        XCTAssertEqual(TravellerRowSync.mergedTravellers(server: ["Ann", "bob"], original: ["Ann"], new: ["Ann", "Bob"]), ["Ann", "bob"])
    }

    func testClearingEveryoneEmptiesTheMergedList() {
        XCTAssertEqual(TravellerRowSync.mergedTravellers(server: ["Ann"], original: ["Ann"], new: []), [])
    }

    // MARK: Encoding

    func testNilTravelersEncodeAsExplicitNull() throws {
        let trip = Trip(familyID: fam, name: "Maui", kind: .trip, travelers: nil)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(trip)) as? [String: Any])
        XCTAssertTrue(obj.keys.contains("travelers"))
        XCTAssertTrue(obj["travelers"] is NSNull)
    }
}

/// The store's writes and the editor's order of operations, against a recording fake.
@MainActor
final class TravellerSyncStoreTests: XCTestCase {
    private let fam = UUID(), tripID = UUID()
    private var shown: [String] = []
    private var originalPresenter: (@MainActor @Sendable (String) -> Void)?

    override func setUp() async throws {
        originalPresenter = ActionErrors.shared.presenter
        ActionErrors.shared.presenter = { [weak self] in self?.shown.append($0) }
    }
    override func tearDown() async throws {
        if let originalPresenter { ActionErrors.shared.presenter = originalPresenter }
        ActionErrors.shared.clear(); shown = []
    }

    private func member(_ name: String) -> FamilyMember {
        let json = #"{"id":"\#(UUID().uuidString)","family_id":"\#(fam.uuidString)","name":"\#(name)","created_at":"2026-01-01T00:00:00Z"}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try! d.decode(FamilyMember.self, from: Data(json.utf8))
    }

    private func attendee(_ m: FamilyMember, _ s: RSVPStatus = .going) -> TripAttendee {
        TripAttendee(id: UUID(), tripID: tripID, familyID: fam, memberID: m.id, name: nil, status: s)
    }

    /// Records every call; each knob makes one call misbehave.
    @MainActor final class Fake {
        var travellers: [String]? = []
        var rows: [TripAttendee] = []
        var readFails = false, rowsFail = false
        var goingCount = 1, deleteCount = 1, insertCount = 1
        var insertError: Error?
        var calls: [String] = []
        var io: TravellerRowsIO {
            TravellerRowsIO(
                readTravellers: { _ in self.calls.append("readTravellers"); if self.readFails { throw URLError(.notConnectedToInternet) }; return self.travellers },
                readRows: { _, _ in self.calls.append("readRows"); if self.rowsFail { throw URLError(.timedOut) }; return self.rows },
                setGoing: { ids in self.calls.append("setGoing"); return self.goingCount },
                delete: { ids in self.calls.append("delete"); return self.deleteCount },
                insert: { _, _, _ in self.calls.append("insert"); if let e = self.insertError { throw e }; return self.insertCount })
        }
        var wrote: Bool { calls.contains { ["setGoing", "delete", "insert"].contains($0) } }
    }

    private func store(_ fake: Fake) -> TripModeStore {
        let s = TripModeStore(); s.travellerIO = fake.io; return s
    }

    func testPreflightFailureMeansNothingIsSaved() async {
        let fake = Fake(); fake.readFails = true
        var saved = false
        let trip = Trip(id: tripID, familyID: fam, name: "T", kind: .trip, travelers: ["Ann"])
        let out = await store(fake).saveWithTravellers(trip, originalTravellers: [], originalKind: .trip, neverSaved: false, roster: [],
                                                      saveTrip: { _ in saved = true; return true }, afterSave: { true })
        XCTAssertEqual(out, .notSaved); XCTAssertFalse(saved); XCTAssertFalse(fake.wrote)
        XCTAssertEqual(shown, ["Couldn't check who's going. Nothing was saved."])
    }

    func testFullPageMeansNoPreflightAndNoWrites() async {
        let ann = member("Ann"), fake = Fake()
        fake.rows = (0..<TravellerRowsIO.pageLimit).map { _ in attendee(ann) }
        let pre = await store(fake).preflight(tripID: tripID)
        XCTAssertNil(pre)
        let ok = await store(fake).syncTravellers(tripID: tripID, familyID: fam, original: [], new: ["Ann"], roster: [ann])
        XCTAssertFalse(ok); XCTAssertFalse(fake.wrote)
    }

    func testTripSaveRefusedMeansNoAttendeeWrites() async {
        let ann = member("Ann"), fake = Fake()
        let trip = Trip(id: tripID, familyID: fam, name: "T", kind: .trip, travelers: ["Ann"])
        let out = await store(fake).saveWithTravellers(trip, originalTravellers: [], originalKind: .trip, neverSaved: false, roster: [ann],
                                                      saveTrip: { _ in false }, afterSave: { true })
        XCTAssertEqual(out, .notSaved); XCTAssertFalse(fake.wrote)
    }

    func testTripsStoreUpsertWithZeroRowsIsRefused() async {
        let trips = TripsStore()
        trips.tripWriteIO = { _ in [] }
        let ok = await trips.save(Trip(familyID: fam, name: "T"))
        XCTAssertFalse(ok)
        XCTAssertTrue(shown.contains("Only a family admin can change this plan."), "\(shown)")
    }

    func testAddedPersonIsInsertedAndLoadFollows() async {
        let ann = member("Ann"), fake = Fake()
        let ok = await store(fake).syncTravellers(tripID: tripID, familyID: fam, original: [], new: ["Ann"], roster: [ann])
        XCTAssertTrue(ok); XCTAssertEqual(fake.calls, ["readRows", "insert"]); XCTAssertTrue(shown.isEmpty)
    }

    func testUpdateZeroRowsIsReportedAndFails() async {
        let ann = member("Ann"), fake = Fake()
        fake.rows = [attendee(ann, .declined)]; fake.goingCount = 0
        let ok = await store(fake).syncTravellers(tripID: tripID, familyID: fam, original: [], new: ["Ann"], roster: [ann])
        XCTAssertFalse(ok); XCTAssertEqual(shown.count, 1)
    }

    func testDeleteZeroRowsIsSuccess() async {
        let ann = member("Ann"), fake = Fake()
        fake.rows = [attendee(ann)]; fake.deleteCount = 0
        let ok = await store(fake).syncTravellers(tripID: tripID, familyID: fam, original: ["Ann"], new: [], roster: [ann])
        XCTAssertTrue(ok); XCTAssertTrue(shown.isEmpty)
    }

    func testInsertUniqueViolationIsSuccess() async {
        let ann = member("Ann"), fake = Fake()
        fake.insertError = PostgrestError(code: "23505", message: "duplicate key value violates unique constraint \"fam_trip_attendees_uniq_member\"")
        let ok = await store(fake).syncTravellers(tripID: tripID, familyID: fam, original: [], new: ["Ann"], roster: [ann])
        XCTAssertTrue(ok); XCTAssertTrue(shown.isEmpty)
    }

    func testOtherInsertErrorFails() async {
        let ann = member("Ann"), fake = Fake()
        fake.insertError = PostgrestError(code: "42501", message: "denied")
        let ok = await store(fake).syncTravellers(tripID: tripID, familyID: fam, original: [], new: ["Ann"], roster: [ann])
        XCTAssertFalse(ok); XCTAssertEqual(shown.count, 1)
    }

    func testSyncFailureAfterTripSaveKeepsEditorOpen() async {
        let ann = member("Ann"), fake = Fake()
        fake.travellers = []; fake.insertError = PostgrestError(code: "42501", message: "denied")
        let trip = Trip(id: tripID, familyID: fam, name: "T", kind: .trip, travelers: ["Ann"])
        var savedTravellers: [String]?
        let out = await store(fake).saveWithTravellers(trip, originalTravellers: [], originalKind: .trip, neverSaved: false, roster: [ann],
                                                      saveTrip: { savedTravellers = $0.travelers; return true }, afterSave: { true })
        XCTAssertEqual(out, .savedButSyncFailed); XCTAssertEqual(savedTravellers, ["Ann"])
        XCTAssertEqual(shown, ["Saved the trip, but couldn't update who's going. Tap Save to try again."])
    }

    func testStaleSaveKeepsBothChanges() async {
        let fake = Fake(); fake.travellers = ["Ann", "Cy"]
        let trip = Trip(id: tripID, familyID: fam, name: "T", kind: .trip, travelers: ["Ann", "Eve"])
        var saved: [String]?
        let out = await store(fake).saveWithTravellers(trip, originalTravellers: ["Ann"], originalKind: .trip, neverSaved: false, roster: [],
                                                      saveTrip: { saved = $0.travelers; return true }, afterSave: { true })
        XCTAssertEqual(out, .saved); XCTAssertEqual(saved, ["Ann", "Cy", "Eve"])
    }

    func testServerAddedNameWithDeclinedRowStaysDeclinedOnAStaleSave() async {
        let ann = member("Ann"), eve = member("Eve"), fake = Fake()
        fake.travellers = ["Ann"]          // another device added Ann; her row there is declined
        fake.rows = [attendee(ann, .declined)]
        let trip = Trip(id: tripID, familyID: fam, name: "T", kind: .trip, travelers: ["Eve"])
        let out = await store(fake).saveWithTravellers(trip, originalTravellers: [], originalKind: .trip, neverSaved: false, roster: [ann, eve],
                                                      saveTrip: { _ in true }, afterSave: { true })
        XCTAssertEqual(out, .saved)
        XCTAssertFalse(fake.calls.contains("setGoing"), "Ann is not her change")
        XCTAssertEqual(fake.calls.filter { $0 == "insert" }.count, 1)
    }

    func testNamedButNeverSavedTripIsNotRefusedAtPreflight() async {
        let ann = member("Ann"), fake = Fake()
        fake.travellers = nil   // no server row yet
        let trip = Trip(id: tripID, familyID: fam, name: "Plan a trip here", kind: .trip, travelers: ["Ann"])
        var saved = false
        let out = await store(fake).saveWithTravellers(trip, originalTravellers: [], originalKind: .trip, neverSaved: true, roster: [ann],
                                                      saveTrip: { _ in saved = true; return true }, afterSave: { true })
        XCTAssertEqual(out, .saved); XCTAssertTrue(saved); XCTAssertTrue(shown.isEmpty)
        XCTAssertFalse(fake.calls.contains("readTravellers"))
    }

    func testCombinedCallOrderIsPreflightThenTripSaveThenSync() async {
        let ann = member("Ann"), fake = Fake()
        fake.travellers = []
        let trip = Trip(id: tripID, familyID: fam, name: "T", kind: .trip, travelers: ["Ann"])
        let out = await store(fake).saveWithTravellers(trip, originalTravellers: [], originalKind: .trip, neverSaved: false, roster: [ann],
                                                      saveTrip: { _ in fake.calls.append("saveTrip"); return true },
                                                      afterSave: { fake.calls.append("startTime"); return true })
        XCTAssertEqual(out, .saved)
        XCTAssertEqual(fake.calls, ["readTravellers", "readRows", "saveTrip", "startTime", "readRows", "insert"])
    }

    func testPartyIsSavedWithoutAnySync() async {
        let fake = Fake()
        let party = Trip(id: tripID, familyID: fam, name: "P", kind: .party, travelers: ["Ann"])
        let out = await store(fake).saveWithTravellers(party, originalTravellers: [], originalKind: .party, neverSaved: false, roster: [],
                                                      saveTrip: { _ in true }, afterSave: { true })
        XCTAssertEqual(out, .saved); XCTAssertTrue(fake.calls.isEmpty)
    }
}
