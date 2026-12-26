import XCTest
@testable import Horizon

/// F2: the one countdown wording table, on civil-day ordinals.
final class CountdownWordingTests: XCTestCase {
    private func text(_ away: Int, end: Int? = nil) -> String {
        CountdownWording.describe(daysAway: away, daysLeft: end).text
    }

    func testAheadTable() {
        XCTAssertEqual(text(0), "Today")
        XCTAssertEqual(text(1), "Tomorrow")
        XCTAssertEqual(text(2), "in 2 days")
        XCTAssertEqual(text(12), "in 12 days")
        XCTAssertEqual(text(69), "in 69 days")
        XCTAssertEqual(text(99), "in 99 days")
        XCTAssertEqual(text(100), "in 3 months")
        XCTAssertEqual(text(160), "in 5 months")
    }

    func testPastTable() {
        XCTAssertEqual(text(-1), "Yesterday")
        XCTAssertEqual(text(-3), "3 days ago")
    }

    func testUndated() {
        XCTAssertEqual(CountdownWording.describe(today: 100, start: nil).text, "No dates yet")
    }

    func testUnderWay() {
        // A 3-day plan: starts today (0), tomorrow-ish ends in 2.
        XCTAssertEqual(text(0, end: 2), "Day 1 of 3")
        XCTAssertEqual(text(-1, end: 1), "Day 2 of 3")
        XCTAssertEqual(text(-2, end: 0), "Day 3 of 3")
        XCTAssertTrue(CountdownWording.describe(daysAway: -1, daysLeft: 1).isUnderWay)
    }

    func testAfterItEnded() {
        XCTAssertEqual(text(-3, end: -1), "Yesterday")
        XCTAssertEqual(text(-5, end: -3), "3 days ago")
    }

    func testOneDayPlanToday() {
        XCTAssertEqual(text(0, end: 0), "Today")
        XCTAssertFalse(CountdownWording.describe(daysAway: 0, daysLeft: 0).isUnderWay)
    }

    func testPartsSplitForBigNumbers() {
        let r = CountdownWording.describe(daysAway: 69, daysLeft: nil)
        XCTAssertEqual([r.prefix, r.number, r.unit], ["in", "69", "days"])
        let d = CountdownWording.describe(daysAway: -1, daysLeft: 1)
        XCTAssertEqual([d.prefix, d.number, d.unit], [nil, "Day 2", "of 3"])
    }

    func testOrdinalIgnoresTimeOfDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let late = cal.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 23, minute: 59))!
        let early = cal.date(from: DateComponents(year: 2027, month: 3, day: 11, hour: 0, minute: 1))!
        XCTAssertEqual(CountdownWording.ordinal(of: early, calendar: cal) - CountdownWording.ordinal(of: late, calendar: cal), 1)
    }
}
