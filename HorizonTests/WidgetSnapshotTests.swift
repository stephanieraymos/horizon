import XCTest
import AppShellKit
@testable import Horizon

/// horizon#3: what the Home Screen widget shows, from the snapshot the app writes.
final class WidgetSnapshotTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()

    private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private func item(_ title: String, _ day: String, end: String? = nil) -> HorizonWidgetSnapshot.Item {
        .init(id: title, title: title, day: day, endDay: end, badge: "Trip", systemImage: "airplane", link: nil)
    }

    private func snap(_ items: [HorizonWidgetSnapshot.Item], writtenAt: Date) -> HorizonWidgetSnapshot {
        HorizonWidgetSnapshot(state: .ready, items: items, writtenAt: writtenAt)
    }

    func testNeverWrittenOrSignedOutShowsSignIn() {
        XCTAssertEqual(HorizonWidgetSnapshot.display(nil, at: Date(), calendar: cal), .signedOut)
        XCTAssertEqual(HorizonWidgetSnapshot.display(.signedOut(), at: Date(), calendar: cal), .signedOut)
    }

    func testCountsCalendarDaysNotHours() {
        let s = snap([item("Maui", "2026-12-20")], writtenAt: at(2026, 12, 8))
        // 11 PM on the 8th is still 12 days away, not 11.x rounded.
        guard case .countdown(_, let away, nil, false) = HorizonWidgetSnapshot.display(s, at: at(2026, 12, 8, 23), calendar: cal)
        else { return XCTFail() }
        XCTAssertEqual(away, 12)
    }

    func testRollsOverAtMidnightWithoutTheApp() {
        let s = snap([item("Dinner", "2026-12-09"), item("Maui", "2026-12-20")], writtenAt: at(2026, 12, 8))
        XCTAssertEqual(HorizonWidgetSnapshot.display(s, at: at(2026, 12, 8), calendar: cal),
                       .countdown(item: item("Dinner", "2026-12-09"), daysAway: 1, daysLeft: nil, stale: false))
        XCTAssertEqual(HorizonWidgetSnapshot.display(s, at: at(2026, 12, 9, 0), calendar: cal),
                       .countdown(item: item("Dinner", "2026-12-09"), daysAway: 0, daysLeft: nil, stale: false))
        // The day after, the dinner is over and the next item takes its place.
        XCTAssertEqual(HorizonWidgetSnapshot.display(s, at: at(2026, 12, 10, 0), calendar: cal),
                       .countdown(item: item("Maui", "2026-12-20"), daysAway: 10, daysLeft: nil, stale: false))
    }

    func testPlanUnderWayCountsDaysLeft() {
        let tahoe = item("Tahoe", "2026-12-07", end: "2026-12-10")
        let s = snap([tahoe], writtenAt: at(2026, 12, 8))
        XCTAssertEqual(HorizonWidgetSnapshot.display(s, at: at(2026, 12, 8), calendar: cal),
                       .countdown(item: tahoe, daysAway: -1, daysLeft: 2, stale: false))
        // Last day: still under way (daysLeft 0), not "Today" / "It's here".
        XCTAssertEqual(HorizonWidgetSnapshot.display(s, at: at(2026, 12, 10), calendar: cal),
                       .countdown(item: tahoe, daysAway: -3, daysLeft: 0, stale: false))
        XCTAssertEqual(HorizonWidgetSnapshot.display(s, at: at(2026, 12, 11), calendar: cal), .empty(stale: false))
    }

    func testSingleDayItemTodayIsNotUnderWay() {
        let dinner = item("Dinner", "2026-12-08")
        let s = snap([dinner], writtenAt: at(2026, 12, 8))
        XCTAssertEqual(HorizonWidgetSnapshot.display(s, at: at(2026, 12, 8), calendar: cal),
                       .countdown(item: dinner, daysAway: 0, daysLeft: nil, stale: false))
        let sameDay = item("Show", "2026-12-08", end: "2026-12-08")
        XCTAssertEqual(HorizonWidgetSnapshot.display(snap([sameDay], writtenAt: at(2026, 12, 8)), at: at(2026, 12, 8), calendar: cal),
                       .countdown(item: sameDay, daysAway: 0, daysLeft: nil, stale: false))
    }

    func testLabels() {
        typealias S = HorizonWidgetSnapshot
        // Under way: "Day N" / "of M" (daysAway <= 0, daysLeft = days to the end).
        XCTAssertEqual(S.labels(daysAway: 0, daysLeft: 2).big, "Day 1")
        XCTAssertEqual(S.labels(daysAway: -1, daysLeft: 1).big, "Day 2")
        XCTAssertEqual(S.labels(daysAway: -1, daysLeft: 1).caption, "of 3")
        XCTAssertEqual(S.labels(daysAway: -2, daysLeft: 0).big, "Day 3")
        XCTAssertEqual(S.labels(daysAway: -2, daysLeft: 0).caption, "of 3")
        XCTAssertEqual(S.labels(daysAway: 0, daysLeft: nil).big, "Today")
        XCTAssertEqual(S.labels(daysAway: 0, daysLeft: nil).caption, "")
        XCTAssertEqual(S.labels(daysAway: 1, daysLeft: nil).big, "Tomorrow")
        let far = S.labels(daysAway: 69, daysLeft: nil)
        XCTAssertEqual([far.prefix, far.big, far.caption], ["in", "69", "days"])
        let months = S.labels(daysAway: 160, daysLeft: nil)
        XCTAssertEqual([months.prefix, months.big, months.caption], ["in", "5", "months"])
    }

    func testAccountPublishGate() {
        // Cold launch: session not restored yet, never clear.
        XCTAssertEqual(AccountPublishGate.decide(authResolved: false, sessionUnavailable: false, signedIn: false, loaded: false), .wait)
        XCTAssertEqual(AccountPublishGate.decide(authResolved: false, sessionUnavailable: false, signedIn: false, loaded: true), .wait)
        // A real sign-out clears.
        XCTAssertEqual(AccountPublishGate.decide(authResolved: true, sessionUnavailable: false, signedIn: false, loaded: false), .clear)
        // Signed in but not every source loaded: no partial snapshot.
        XCTAssertEqual(AccountPublishGate.decide(authResolved: true, sessionUnavailable: false, signedIn: true, loaded: false), .wait)
        XCTAssertEqual(AccountPublishGate.decide(authResolved: true, sessionUnavailable: false, signedIn: true, loaded: true), .publish)
    }

    /// Offline launch, expired token: `initialSession` nil with the session still stored.
    /// The widget and Spotlight keep what they have instead of clearing.
    func testStoredButUnrefreshedSessionNeverClears() {
        XCTAssertEqual(AccountPublishGate.decide(authResolved: true, sessionUnavailable: true, signedIn: false, loaded: false), .wait)
        XCTAssertEqual(AccountPublishGate.decide(authResolved: true, sessionUnavailable: true, signedIn: false, loaded: true), .wait)
    }

    /// One auth event, read for "is she signed in".
    func testAuthEventRead() {
        // The defect: offline refresh of an expired stored token.
        XCTAssertEqual(AuthEventRead.classify(isInitialSession: true, hasSession: false, hasStoredSession: true),
                       .storedSessionUnavailable)
        // Genuine first launch / never signed in.
        XCTAssertEqual(AuthEventRead.classify(isInitialSession: true, hasSession: false, hasStoredSession: false), .signedOut)
        // Real signedOut (explicit sign-out, dead refresh token: the SDK deletes the stored session first).
        XCTAssertEqual(AuthEventRead.classify(isInitialSession: false, hasSession: false, hasStoredSession: false), .signedOut)
        // A nil session on any other event is signed out even if something is still stored.
        XCTAssertEqual(AuthEventRead.classify(isInitialSession: false, hasSession: false, hasStoredSession: true), .signedOut)
        XCTAssertEqual(AuthEventRead.classify(isInitialSession: true, hasSession: true, hasStoredSession: true), .signedIn)
        XCTAssertEqual(AuthEventRead.classify(isInitialSession: false, hasSession: true, hasStoredSession: true), .signedIn)
    }

    func testEmptyAndStale() {
        XCTAssertEqual(HorizonWidgetSnapshot.display(snap([], writtenAt: at(2026, 12, 8)), at: at(2026, 12, 8), calendar: cal),
                       .empty(stale: false))
        let old = snap([item("Maui", "2026-12-20")], writtenAt: at(2026, 12, 1))
        guard case .countdown(_, 12, nil, true) = HorizonWidgetSnapshot.display(old, at: at(2026, 12, 8), calendar: cal)
        else { return XCTFail("a snapshot a week old is marked stale") }
    }

    func testMidnightsAreLocalDayStarts() {
        let m = HorizonWidgetSnapshot.nextMidnights(after: at(2026, 12, 8, 15), count: 3, calendar: cal)
        XCTAssertEqual(m, [at(2026, 12, 9, 0), at(2026, 12, 10, 0), at(2026, 12, 11, 0)])
    }

    func testDayStringRoundTrips() {
        let d = at(2026, 3, 8, 1)   // DST day
        XCTAssertEqual(HorizonWidgetSnapshot.dayString(d, calendar: cal), "2026-03-08")
        XCTAssertEqual(HorizonWidgetSnapshot.day("2026-03-08", calendar: cal), cal.startOfDay(for: d))
    }

    func testWriteSkipsUnchangedAndClearReplaces() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WidgetSnapshotTests.\(UUID().uuidString)"))
        let s = snap([item("Maui", "2026-12-20")], writtenAt: Date())
        XCTAssertTrue(HorizonWidgetSnapshot.write(s, to: defaults))
        XCTAssertFalse(HorizonWidgetSnapshot.write(s, to: defaults), "same items: no write, no reload")
        XCTAssertTrue(HorizonWidgetSnapshot.write(.signedOut(), to: defaults))
        XCTAssertEqual(HorizonWidgetSnapshot.read(from: defaults)?.state, .signedOut)
        XCTAssertEqual(HorizonWidgetSnapshot.read(from: defaults)?.items, [])
    }

    @MainActor
    func testItemsFromCountdownsKeepOrderLinksAndPlanEnd() {
        let familyID = UUID()
        let today = Calendar.current.startOfDay(for: Date())
        let depart = Calendar.current.date(byAdding: .day, value: 5, to: today)!
        let back = Calendar.current.date(byAdding: .day, value: 8, to: today)!
        let trip = Trip(familyID: familyID, name: "Maui", kind: .trip, destination: "Maui",
                        departDate: depart, returnDate: back)
        let list = CountdownBuilder.build(trips: [trip], events: [], birthdays: [])
        let items = WidgetSync.items(from: list)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title, "Maui")
        XCTAssertEqual(items[0].day, HorizonWidgetSnapshot.dayString(depart))
        XCTAssertEqual(items[0].endDay, HorizonWidgetSnapshot.dayString(back))
        XCTAssertEqual(items[0].link, "horizon://trip/\(trip.id.uuidString)")
    }

    // MARK: Trip Mode (horizon#22)

    private func mode(_ start: String, _ end: String) -> HorizonWidgetSnapshot.TripMode {
        .init(tripID: "t", title: "Maui", startDay: start, endDay: end, link: "horizon://trip/t")
    }

    private func snap(_ items: [HorizonWidgetSnapshot.Item] = [], mode: HorizonWidgetSnapshot.TripMode?,
                      writtenAt: Date) -> HorizonWidgetSnapshot {
        HorizonWidgetSnapshot(state: .ready, items: items, writtenAt: writtenAt, tripMode: mode)
    }

    func testTripDayCountsFromTheFirstAwayDayAndRollsOverAtMidnight() {
        let m = mode("2026-12-20", "2026-12-24")
        let s = snap([item("Dinner", "2026-12-22")], mode: m, writtenAt: at(2026, 12, 20))
        XCTAssertEqual(HorizonWidgetSnapshot.display(s, at: at(2026, 12, 20), calendar: cal),
                       .tripDay(tripMode: m, day: 1, total: 5, stale: false))
        XCTAssertEqual(HorizonWidgetSnapshot.display(s, at: at(2026, 12, 22, 23), calendar: cal),
                       .tripDay(tripMode: m, day: 3, total: 5, stale: false))
        // A snapshot older than the stale window is marked stale but still rolls over.
        let fresh = snap([item("Dinner", "2026-12-22")], mode: m, writtenAt: at(2026, 12, 24))
        // The return day is still away; the next one falls back to the countdown.
        XCTAssertEqual(HorizonWidgetSnapshot.display(fresh, at: at(2026, 12, 24, 23), calendar: cal),
                       .tripDay(tripMode: m, day: 5, total: 5, stale: false))
        XCTAssertEqual(HorizonWidgetSnapshot.display(fresh, at: at(2026, 12, 25), calendar: cal), .empty(stale: false))
    }

    func testTripDayIsNotShownBeforeItsFirstDayOrWithoutTheField() {
        let m = mode("2026-12-20", "2026-12-24")
        let early = snap([item("Maui", "2026-12-20")], mode: m, writtenAt: at(2026, 12, 18))
        guard case .countdown = HorizonWidgetSnapshot.display(early, at: at(2026, 12, 19), calendar: cal)
        else { return XCTFail("the day before: still a countdown") }
        guard case .countdown = HorizonWidgetSnapshot.display(snap([item("Maui", "2026-12-20")], mode: nil, writtenAt: at(2026, 12, 20)),
                                                              at: at(2026, 12, 20), calendar: cal)
        else { return XCTFail("no field, no Trip Mode") }
    }

    func testTripDayLabels() {
        XCTAssertEqual(HorizonWidgetSnapshot.tripDayLabels(day: 2, total: 5).big, "Day 2")
        XCTAssertEqual(HorizonWidgetSnapshot.tripDayLabels(day: 2, total: 5).caption, "of 5")
    }

    func testAnOldSnapshotWithoutTripModeStillDecodes() throws {
        let old = #"{"state":"ready","items":[],"writtenAt":0}"#
        let decoded = try JSONDecoder().decode(HorizonWidgetSnapshot.self, from: Data(old.utf8))
        XCTAssertNil(decoded.tripMode)
    }

    func testWriteNoticesATripModeChange() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WidgetSnapshotTests.\(UUID().uuidString)"))
        let items = [item("Maui", "2026-12-20")]
        XCTAssertTrue(HorizonWidgetSnapshot.write(snap(items, mode: nil, writtenAt: Date()), to: defaults))
        XCTAssertFalse(HorizonWidgetSnapshot.write(snap(items, mode: nil, writtenAt: Date()), to: defaults))
        let on = mode("2026-12-20", "2026-12-24")
        XCTAssertTrue(HorizonWidgetSnapshot.write(snap(items, mode: on, writtenAt: Date()), to: defaults),
                      "same items, Trip Mode turned on: must write and reload")
        XCTAssertFalse(HorizonWidgetSnapshot.write(snap(items, mode: on, writtenAt: Date()), to: defaults))
        XCTAssertTrue(HorizonWidgetSnapshot.write(snap(items, mode: nil, writtenAt: Date()), to: defaults),
                      "Trip Mode turned off: must write too")
        XCTAssertNil(HorizonWidgetSnapshot.read(from: defaults)?.tripMode)
    }

    @MainActor
    func testWidgetFieldComesFromTheAwayTripOnly() {
        let trip = Trip(familyID: UUID(), name: "Maui", kind: .trip)
        let w = TripModeWindow(tripID: trip.id.uuidString, plannedStart: "2026-12-20", plannedEnd: "2026-12-24",
                               start: "2026-12-18", end: "2026-12-24")
        let field = WidgetSync.tripMode(from: TripModeAway(dayNumber: 2, totalDays: 7, window: w), trips: [trip])
        XCTAssertEqual(field?.title, "Maui")
        XCTAssertEqual(field?.startDay, "2026-12-18")
        XCTAssertEqual(field?.link, "horizon://trip/\(trip.id.uuidString)")
        XCTAssertNil(WidgetSync.tripMode(from: nil, trips: [trip]))
    }

    @MainActor
    func testUnknownTripModeCarriesThePreviousFieldForward() {
        let trip = Trip(familyID: UUID(), name: "Maui", kind: .trip)
        let prev = mode("2026-12-20", "2026-12-24")
        XCTAssertEqual(WidgetSync.tripModeField(state: .unknown, trips: [trip], previous: prev), prev)
        XCTAssertNil(WidgetSync.tripModeField(state: .unknown, trips: [trip], previous: nil))
        XCTAssertNil(WidgetSync.tripModeField(state: .home, trips: [trip], previous: prev), "home clears it")
        let w = TripModeWindow(tripID: trip.id.uuidString, plannedStart: "2026-12-20", plannedEnd: "2026-12-24",
                               start: "2026-12-20", end: "2026-12-24")
        let away = TripModeState.away(TripModeAway(dayNumber: 1, totalDays: 5, window: w))
        XCTAssertEqual(WidgetSync.tripModeField(state: away, trips: [trip], previous: nil)?.title, "Maui")
    }
}
