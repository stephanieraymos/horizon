import XCTest
import AppShellKit
@testable import Horizon

/// horizon#22: the pure Trip Mode rule. Days are "yyyy-MM-dd" keys; nothing here compares a `Date`.
final class TripModeRuleTests: XCTestCase {
    private func trip(_ id: String, _ start: String?, _ end: String? = nil, isTrip: Bool = true,
                      archived: Bool = false, traveller: Bool = true) -> TripModeCandidate {
        TripModeCandidate(id: id, startDay: start, endDay: end, isTrip: isTrip,
                          isArchived: archived, isTraveller: traveller)
    }

    private func state(_ today: String, _ trips: [TripModeCandidate], _ overrides: [TripModeOverrideDays] = [],
                       loaded: Bool = true) -> TripModeState {
        TripModeRule.state(today: today, loaded: loaded, candidates: trips, overrides: overrides)
    }

    private func away(_ s: TripModeState) -> (id: String, day: Int, of: Int)? {
        guard let a = s.away else { return nil }
        return (a.tripID, a.dayNumber, a.totalDays)
    }

    // MARK: Day keys

    func testDayArithmeticAcrossMonthYearAndLeapDay() {
        XCTAssertEqual(TripModeDay.adding(1, to: "2026-12-31"), "2027-01-01")
        XCTAssertEqual(TripModeDay.adding(-1, to: "2027-03-01"), "2027-02-28")
        XCTAssertEqual(TripModeDay.adding(1, to: "2028-02-28"), "2028-02-29")
        XCTAssertEqual(TripModeDay.daysBetween("2026-12-20", "2026-12-25"), 5)
        XCTAssertEqual(TripModeDay.daysBetween("2026-12-25", "2026-12-20"), -5)
        XCTAssertEqual(TripModeDay.daysBetween("2026-03-07", "2026-03-09"), 2) // spans a DST change, still whole days
        XCTAssertNil(TripModeDay.ordinal("2026-02-30"))
        XCTAssertNil(TripModeDay.ordinal("garbage"))
    }

    func testKeyUsesTheCalendarsOwnZone() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        // 2026-12-24 03:00 UTC is still the 23rd in Los Angeles.
        let d = Date(timeIntervalSince1970: 1_798_081_200)
        XCTAssertEqual(TripModeDay.key(for: d, calendar: cal), "2026-12-23")
    }

    // MARK: Which plans count

    func testNothingLoadedIsUnknownNeverHome() {
        XCTAssertEqual(state("2026-12-23", [trip("a", "2026-12-20", "2026-12-25")], loaded: false), .unknown)
        XCTAssertEqual(state("not-a-day", []), .unknown)
    }

    func testNoTripsIsHome() {
        XCTAssertEqual(state("2026-12-23", []), .home)
    }

    func testReturnDayCountsAndTheDayAfterIsHome() {
        let t = trip("a", "2026-12-20", "2026-12-25")
        XCTAssertEqual(state("2026-12-19", [t]), .home)
        XCTAssertEqual(away(state("2026-12-20", [t]))?.day, 1)
        XCTAssertEqual(away(state("2026-12-25", [t]))?.day, 6)   // return day is still away
        XCTAssertEqual(away(state("2026-12-25", [t]))?.of, 6)
        XCTAssertEqual(state("2026-12-26", [t]), .home)
    }

    func testDayTripAndNoReturnDateAreOneDay() {
        let dayTrip = trip("a", "2026-12-23", "2026-12-23")
        let noReturn = trip("b", "2026-12-23")
        XCTAssertEqual(away(state("2026-12-23", [dayTrip]))?.of, 1)
        XCTAssertEqual(away(state("2026-12-23", [noReturn]))?.of, 1)
        XCTAssertEqual(state("2026-12-24", [noReturn]), .home)
    }

    func testReturnBeforeDepartureIsTreatedAsOneDay() {
        let t = trip("a", "2026-12-23", "2026-12-20")
        XCTAssertEqual(away(state("2026-12-23", [t]))?.of, 1)
        XCTAssertEqual(state("2026-12-22", [t]), .home)
    }

    func testPartiesArchivedSomedayAndNonTravellersNeverCount() {
        XCTAssertEqual(state("2026-12-23", [trip("a", "2026-12-20", "2026-12-25", isTrip: false)]), .home)
        XCTAssertEqual(state("2026-12-23", [trip("a", "2026-12-20", "2026-12-25", archived: true)]), .home)
        XCTAssertEqual(state("2026-12-23", [trip("a", nil, "2026-12-25")]), .home)
        XCTAssertEqual(state("2026-12-23", [trip("a", "2026-12-20", "2026-12-25", traveller: false)]), .home)
    }

    func testInnermostTripWins() {
        let outer = trip("outer", "2026-12-20", "2026-12-30")
        let inner = trip("inner", "2026-12-23", "2026-12-24")
        XCTAssertEqual(away(state("2026-12-23", [outer, inner]))?.id, "inner")
        XCTAssertEqual(away(state("2026-12-23", [inner, outer]))?.id, "inner")
        // Outside the inner trip the outer one is back, and its day count is its own.
        let after = away(state("2026-12-25", [outer, inner]))
        XCTAssertEqual(after?.id, "outer")
        XCTAssertEqual(after?.day, 6)
        XCTAssertEqual(after?.of, 11)
    }

    func testEqualLengthTiesAreStable() {
        let a = trip("a", "2026-12-23", "2026-12-24")
        let b = trip("b", "2026-12-22", "2026-12-23")
        XCTAssertEqual(away(state("2026-12-23", [a, b]))?.id, "a")   // later start
        let c = trip("c", "2026-12-23", "2026-12-24")
        XCTAssertEqual(away(state("2026-12-23", [c, a]))?.id, "a")   // then smaller id
    }

    // MARK: Overrides

    func testEarlyStartCountsFromThatDayAndDayOneIsTheStartDay() {
        let t = trip("a", "2026-12-25", "2026-12-28")
        let o = TripModeOverrideDays(tripID: "a", startsOn: "2026-12-23", endsOn: nil)
        XCTAssertEqual(state("2026-12-22", [t], [o]), .home)
        let s = away(state("2026-12-23", [t], [o]))
        XCTAssertEqual(s?.day, 1)
        XCTAssertEqual(s?.of, 6)
        XCTAssertEqual(away(state("2026-12-25", [t], [o]))?.day, 3)
    }

    func testEarlyStartIsCappedAtSevenDays() {
        let t = trip("a", "2026-12-25", "2026-12-28")
        let seven = TripModeOverrideDays(tripID: "a", startsOn: "2026-12-18", endsOn: nil)
        let eight = TripModeOverrideDays(tripID: "a", startsOn: "2026-12-17", endsOn: nil)
        XCTAssertEqual(away(state("2026-12-18", [t], [seven]))?.of, 11)
        XCTAssertEqual(state("2026-12-17", [t], [eight]), .home)      // ignored: planned dates apply
        XCTAssertEqual(state("2026-12-24", [t], [eight]), .home)
        XCTAssertEqual(away(state("2026-12-25", [t], [eight]))?.of, 4)
    }

    func testEndedEarlyMakesTheRestOfTheTripHome() {
        let t = trip("a", "2026-12-20", "2026-12-28")
        let o = TripModeOverrideDays(tripID: "a", startsOn: nil, endsOn: "2026-12-22")
        XCTAssertEqual(away(state("2026-12-22", [t], [o]))?.of, 3)
        XCTAssertEqual(state("2026-12-23", [t], [o]), .home)
        XCTAssertEqual(state("2026-12-28", [t], [o]), .home)
    }

    func testEndingTheDayItStartedLeavesNothingAway() {
        // Started early on the 18th, ended the same day: the end is the day before the start.
        let t = trip("a", "2026-12-20", "2026-12-28")
        let o = TripModeOverrideDays(tripID: "a", startsOn: "2026-12-18", endsOn: "2026-12-17")
        XCTAssertEqual(state("2026-12-18", [t], [o]), .home)
        XCTAssertNil(TripModeRule.window(for: t, override: o))
    }

    func testAnEndAfterTheReturnOrFarBeforeTheTripIsStale() {
        let t = trip("a", "2026-12-20", "2026-12-24")
        let late = TripModeOverrideDays(tripID: "a", startsOn: nil, endsOn: "2026-12-30")
        let ancient = TripModeOverrideDays(tripID: "a", startsOn: nil, endsOn: "2026-11-01")
        XCTAssertEqual(away(state("2026-12-24", [t], [late]))?.of, 5)
        XCTAssertEqual(away(state("2026-12-24", [t], [ancient]))?.of, 5)
    }

    func testAnOverrideForAnotherTripOrAfterTheTripIsIgnored() {
        let t = trip("a", "2026-12-20", "2026-12-24")
        let other = TripModeOverrideDays(tripID: "zzz", startsOn: "2026-12-18", endsOn: nil)
        XCTAssertEqual(state("2026-12-18", [t], [other]), .home)
        XCTAssertEqual(state("2026-12-26", [t], [TripModeOverrideDays(tripID: "a", startsOn: "2026-12-18", endsOn: nil)]), .home)
    }

    func testBothOverridesTogether() {
        let t = trip("a", "2026-12-25", "2026-12-30")
        let o = TripModeOverrideDays(tripID: "a", startsOn: "2026-12-23", endsOn: "2026-12-27")
        XCTAssertEqual(away(state("2026-12-27", [t], [o]))?.day, 5)
        XCTAssertEqual(away(state("2026-12-27", [t], [o]))?.of, 5)
        XCTAssertEqual(state("2026-12-28", [t], [o]), .home)
    }

    func testWindowFlagsForTheCard() {
        let t = trip("a", "2026-12-25", "2026-12-30")
        let w = TripModeRule.window(for: t, override: TripModeOverrideDays(tripID: "a", startsOn: "2026-12-23", endsOn: "2026-12-27"))
        XCTAssertEqual(w?.startedEarly, true)
        XCTAssertEqual(w?.endedEarly, true)
        XCTAssertEqual(TripModeRule.window(for: t, override: nil)?.startedEarly, false)
    }
}
