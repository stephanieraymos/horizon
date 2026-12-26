import XCTest
@testable import Horizon

/// H2: "Do next" selection and order, Trip Mode's bookings for today, and the hero weather plan.
final class HomeDoNextModelTests: XCTestCase {
    private let cal = Calendar.current
    private let familyID = UUID()
    private lazy var today: Date = cal.startOfDay(for: Date())
    private lazy var todayOrd = CountdownWording.ordinal(of: today, calendar: cal)

    private func day(_ n: Int, hour: Int = 0) -> Date {
        cal.date(byAdding: .hour, value: hour, to: cal.date(byAdding: .day, value: n, to: today)!)!
    }

    private func trip(_ name: String, from: Int?, to: Int? = nil, archived: Bool = false) -> Trip {
        Trip(familyID: familyID, name: name, kind: .trip,
             departDate: from.map { day($0) }, returnDate: to.map { day($0) }, archived: archived)
    }

    private func todo(_ title: String, on trip: Trip, due: Int? = nil, done: Bool = false, sort: Int = 0) -> TripTodo {
        TripTodo(tripID: trip.id, familyID: familyID, title: title, done: done,
                 dueDate: due.map { day($0) }, sort: sort)
    }

    private func build(_ todos: [TripTodo], _ trips: [Trip], limit: Int = HomeDoNext.limit) -> HomeDoNext {
        HomeDoNext.build(todos: todos, trips: trips, todayOrd: todayOrd, calendar: cal, limit: limit)
    }

    func testOrdersByDueDateWithOverdueFirstAndUndatedLast() {
        let t = trip("Maui", from: 30, to: 34)
        let result = build([todo("Undated", on: t),
                            todo("Later", on: t, due: 9),
                            todo("Overdue", on: t, due: -3),
                            todo("Soon", on: t, due: 2)], [t], limit: 10)
        XCTAssertEqual(result.items.map(\.todo.title), ["Overdue", "Soon", "Later", "Undated"])
        XCTAssertEqual(result.items.map(\.dueInDays), [-3, 2, 9, nil])
        XCTAssertTrue(result.items[0].isOverdue)
        XCTAssertFalse(result.items[1].isOverdue)
    }

    func testSameDueDayGoesToTheSoonerPlan() {
        let near = trip("Near", from: 5)
        let far = trip("Far", from: 40)
        let result = build([todo("A", on: far, due: 3), todo("B", on: near, due: 3)], [far, near])
        XCTAssertEqual(result.items.map(\.tripName), ["Near", "Far"])
    }

    func testDoneToDosArchivedPlansAndPastPlansAreLeftOut() {
        let live = trip("Live", from: 10)
        let archived = trip("Not going", from: 10, archived: true)
        let over = trip("Over", from: -8, to: -5)
        let undated = trip("Someday", from: nil)
        let result = build([todo("Done", on: live, done: true), todo("Open", on: live),
                            todo("Hidden", on: archived), todo("Past", on: over), todo("Nowhere", on: undated)],
                           [live, archived, over, undated])
        XCTAssertEqual(result.items.map(\.todo.title), ["Open"])
        XCTAssertEqual(result.totalOpen, 1)
    }

    func testAPlanUnderWayStillCounts() {
        let away = trip("Away", from: -1, to: 2)
        XCTAssertEqual(build([todo("Open", on: away)], [away]).items.count, 1)
    }

    func testLimitKeepsTheFirstAndCountsTheRest() {
        let t = trip("Maui", from: 20)
        let todos = (0..<5).map { todo("T\($0)", on: t, due: $0 + 1) }
        let result = build(todos, [t])
        XCTAssertEqual(result.items.map(\.todo.title), ["T0", "T1", "T2"])
        XCTAssertEqual(result.totalOpen, 5)
        XCTAssertEqual(result.moreCount, 2)
    }

    func testTiesBreakOnSortThenTitle() {
        let t = trip("Maui", from: 20)
        let result = build([todo("b", on: t, sort: 1), todo("a", on: t, sort: 1), todo("z", on: t, sort: 0)], [t])
        XCTAssertEqual(result.items.map(\.todo.title), ["z", "a", "b"])
    }

    func testEmptyWhenNothingIsOpen() {
        let t = trip("Maui", from: 20)
        let result = build([], [t])
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.moreCount, 0)
    }

    func testScopeIsUpcomingDatedPlansSoonestFirstAndCapped() {
        let a = trip("A", from: 30), b = trip("B", from: 3), c = trip("C", from: -9, to: -7)
        let d = trip("D", from: 8, archived: true), e = trip("E", from: nil)
        XCTAssertEqual(HomeDoNext.scopeTripIDs(trips: [a, b, c, d, e], todayOrd: todayOrd, calendar: cal), [b.id, a.id])
        XCTAssertEqual(HomeDoNext.scopeTripIDs(trips: [a, b], todayOrd: todayOrd, calendar: cal, cap: 1), [b.id])
    }

    // MARK: Trip Mode's bookings today

    func testTodayBookingsAreThisPlansAndTodaysOnlyInTimeOrder() {
        let t = trip("Tahoe", from: -1, to: 2), other = trip("Other", from: 0)
        func res(_ title: String, _ plan: Trip, _ at: Date) -> Reservation {
            Reservation(familyID: familyID, tripID: plan.id, type: .dining, title: title, startAt: at)
        }
        let rows = [res("Late", t, day(0, hour: 20)), res("Early", t, day(0, hour: 9)),
                    res("Tomorrow", t, day(1, hour: 9)), res("Elsewhere", other, day(0, hour: 10))]
        let out = HomeTodayBookings.select(rows, tripID: t.id, todayOrd: todayOrd, calendar: cal)
        XCTAssertEqual(out.map(\.title), ["Early", "Late"])
        XCTAssertEqual(HomeTodayBookings.select(rows, tripID: t.id, todayOrd: todayOrd, calendar: cal, limit: 1).count, 1)
    }

    // MARK: Hero weather

    func testWeatherPlanForecastTypicalAndNone() {
        let w = 16
        XCTAssertEqual(HomeWeatherPlan.decide(startOrd: 100 + 5, endOrd: 100 + 8, todayOrd: 100, windowDays: w),
                       .forecast(firstOffset: 5, lastOffset: 8))
        // Under way: from today; a long plan is cut at the window.
        XCTAssertEqual(HomeWeatherPlan.decide(startOrd: 98, endOrd: 130, todayOrd: 100, windowDays: w),
                       .forecast(firstOffset: 0, lastOffset: 16))
        // Exactly at the window edge still has a forecast; one past it opens in a day.
        XCTAssertEqual(HomeWeatherPlan.decide(startOrd: 116, endOrd: nil, todayOrd: 100, windowDays: w),
                       .forecast(firstOffset: 16, lastOffset: 16))
        XCTAssertEqual(HomeWeatherPlan.decide(startOrd: 117, endOrd: 120, todayOrd: 100, windowDays: w),
                       .typical(opensInDays: 1))
        XCTAssertEqual(HomeWeatherPlan.decide(startOrd: 160, endOrd: nil, todayOrd: 100, windowDays: w),
                       .typical(opensInDays: 44))
        XCTAssertEqual(HomeWeatherPlan.decide(startOrd: 90, endOrd: 95, todayOrd: 100, windowDays: w), .none)
        XCTAssertEqual(HomeWeatherPlan.decide(startOrd: nil, endOrd: nil, todayOrd: 100, windowDays: w), .none)
    }

    func testWeatherSummaryAveragesAndPicksTheCommonestSky() {
        func d(_ hi: Double, _ lo: Double, _ code: Int, _ pop: Int?) -> DailyWeather {
            DailyWeather(date: Date(), tempMax: hi, tempMin: lo, precipProbability: pop, code: code)
        }
        let s = HomeWeatherSummary.make([d(70, 50, 0, 10), d(74, 52, 3, 40), d(72, 54, 3, nil)])
        XCTAssertEqual(s?.high, 72)
        XCTAssertEqual(s?.low, 52)
        XCTAssertEqual(s?.summary, "Cloudy")
        XCTAssertEqual(s?.rainChance, 40)
        XCTAssertNil(HomeWeatherSummary.make([]))
    }
}
