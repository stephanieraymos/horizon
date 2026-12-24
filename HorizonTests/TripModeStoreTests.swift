import XCTest
@testable import Horizon

/// horizon#22: who counts as a traveller, and what a write sends.
@MainActor
final class TripModeStoreTests: XCTestCase {
    private let family = UUID()

    private func me(_ name: String = "Stephanie Raymos") -> FamilyMember {
        let json = #"{"id":"\#(UUID().uuidString)","family_id":"\#(family.uuidString)","name":"\#(name)","created_at":"2026-01-01T00:00:00Z"}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try! d.decode(FamilyMember.self, from: Data(json.utf8))
    }

    private func trip(_ travelers: [String]?) -> Trip {
        Trip(familyID: family, name: "Maui", kind: .trip, travelers: travelers)
    }

    private func row(_ trip: Trip, member: UUID? = nil, name: String? = nil, _ status: RSVPStatus) -> TripAttendee {
        TripAttendee(id: UUID(), tripID: trip.id, familyID: family, memberID: member, name: name, status: status)
    }

    func testNameInTravelersCountsIgnoringCaseAndSpace() {
        let m = me()
        XCTAssertTrue(TripModeStore.isTraveller(trip: trip(["Joe", "  stephanie raymos "]), me: m, attendees: []))
        XCTAssertFalse(TripModeStore.isTraveller(trip: trip(["Joe"]), me: m, attendees: []))
        XCTAssertFalse(TripModeStore.isTraveller(trip: trip(nil), me: m, attendees: []))
    }

    func testANonDeclinedAttendeeRowCountsWithoutTheName() {
        let m = me(), t = trip(["Joe"])
        for status in [RSVPStatus.going, .maybe, .invited] {
            XCTAssertTrue(TripModeStore.isTraveller(trip: t, me: m, attendees: [row(t, member: m.id, status)]), "\(status)")
        }
    }

    func testDeclinedNeverCountsEvenWhenNamedInTravelers() {
        let m = me(), t = trip(["Stephanie Raymos"])
        XCTAssertFalse(TripModeStore.isTraveller(trip: t, me: m, attendees: [row(t, member: m.id, .declined)]))
        XCTAssertFalse(TripModeStore.isTraveller(trip: t, me: m, attendees: [row(t, name: " STEPHANIE raymos", .declined)]))
    }

    func testOtherPeoplesAndOtherTripsRowsDoNotMatter() {
        let m = me(), t = trip(["Joe"]), other = trip(["Joe"])
        XCTAssertFalse(TripModeStore.isTraveller(trip: t, me: m, attendees: [row(t, member: UUID(), .going)]))
        XCTAssertFalse(TripModeStore.isTraveller(trip: t, me: m, attendees: [row(other, member: m.id, .going)]))
        // Someone else declining does not remove me.
        let mine = trip(["Stephanie Raymos"])
        XCTAssertTrue(TripModeStore.isTraveller(trip: mine, me: m, attendees: [row(mine, member: UUID(), .declined)]))
    }

    func testUpsertBodyWritesExplicitNullsForClearedSides() throws {
        let body = TripModeOverrideWrite(userID: UUID(), tripID: UUID(), startsOn: "2026-12-23", endsOn: nil)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        XCTAssertEqual(obj["starts_on"] as? String, "2026-12-23")
        XCTAssertTrue(obj.keys.contains("ends_on"), "an omitted key would keep the old end on conflict")
        XCTAssertTrue(obj["ends_on"] is NSNull)
    }
}

#if DEBUG
/// `-HorizonDemo` state comes from the real rule over the demo trips, not a hard-coded answer.
@MainActor
final class TripModeDemoTests: XCTestCase {
    func testDemoSeedPutsMemberAwayOnTheTahoeTripThroughTheRule() throws {
        let family = FamilyStore(), trips = TripsStore(), events = EventsStore(), mode = TripModeStore()
        XCTAssertEqual(mode.state(trips: trips, family: family), .unknown)

        DemoMode.seed(family: family, trips: trips, events: events, tripMode: mode, tripSetup: TripSetupStore())
        let away = try XCTUnwrap(mode.state(trips: trips, family: family).away)
        let tahoe = try XCTUnwrap(trips.trips.first { $0.name == "Tahoe weekend" })
        XCTAssertEqual(away.tripID, tahoe.id.uuidString)
        XCTAssertEqual(away.dayNumber, 2)   // under way since yesterday, back in two days
        XCTAssertEqual(away.totalDays, 4)
    }
}
#endif
