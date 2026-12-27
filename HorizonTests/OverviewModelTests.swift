import XCTest
@testable import Horizon

/// T4: the Overview tab's pure rules: next up, counts, and the weather day window (civil-day
/// ordinals, never a Date comparison).
final class OverviewModelTests: XCTestCase {
    private let family = UUID(), trip = UUID()
    private var cal: Calendar { Calendar.current }

    private func day(_ m: Int, _ d: Int, hour: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2027, month: m, day: d, hour: hour))!
    }
    private func todo(_ title: String, due: Date? = nil, done: Bool = false, sort: Int = 0) -> TripTodo {
        TripTodo(tripID: trip, familyID: family, title: title, done: done, dueDate: due, sort: sort)
    }
    private func booking(_ title: String, start: Date?, end: Date? = nil, sort: Int = 0) -> Reservation {
        Reservation(familyID: family, tripID: trip, type: .other, title: title, startAt: start, endAt: end, sort: sort)
    }
    private func pack(_ checked: Bool) -> PackingItem {
        PackingItem(tripID: trip, memberID: nil, item: "x", checked: checked)
    }

    // MARK: next to-do

    func testNextTodoPrefersEarliestDueThenUndated() {
        let list = [todo("undated", sort: 0), todo("later", due: day(7, 20)), todo("sooner", due: day(7, 10)),
                    todo("done", due: day(7, 1), done: true)]
        XCTAssertEqual(OverviewModel.nextTodo(list)?.title, "sooner")
        XCTAssertEqual(OverviewModel.nextTodo([todo("b", sort: 2), todo("a", sort: 1)])?.title, "a")
        XCTAssertNil(OverviewModel.nextTodo([todo("done", done: true)]))
        XCTAssertNil(OverviewModel.nextTodo([]))
    }

    func testSameDayDueTimesAreOneDay() {
        let list = [todo("b", due: day(7, 10, hour: 23), sort: 1), todo("a", due: day(7, 10, hour: 1), sort: 0)]
        XCTAssertEqual(OverviewModel.nextTodo(list)?.title, "a")   // same civil day: list order decides
    }

    func testOverdue() {
        let today = day(7, 10, hour: 12)
        XCTAssertTrue(OverviewModel.isOverdue(todo("x", due: day(7, 9, hour: 23)), today: today))
        XCTAssertFalse(OverviewModel.isOverdue(todo("x", due: day(7, 10, hour: 1)), today: today))
        XCTAssertFalse(OverviewModel.isOverdue(todo("x", due: day(7, 1), done: true), today: today))
        XCTAssertFalse(OverviewModel.isOverdue(todo("x"), today: today))
    }

    // MARK: next booking

    func testNextBookingSkipsPastAndUndated() {
        let today = day(7, 10, hour: 12)
        let list = [booking("past", start: day(7, 5), end: day(7, 6)), booking("nodate", start: nil),
                    booking("later", start: day(7, 20)), booking("soon", start: day(7, 12))]
        XCTAssertEqual(OverviewModel.nextBooking(list, today: today)?.title, "soon")
    }

    func testRunningBookingStillCounts() {
        let today = day(7, 10, hour: 12)
        let stay = booking("stay", start: day(7, 8), end: day(7, 12))
        XCTAssertEqual(OverviewModel.nextBooking([stay, booking("later", start: day(7, 20))], today: today)?.title, "stay")
        XCTAssertNil(OverviewModel.nextBooking([booking("over", start: day(7, 8), end: day(7, 9))], today: today))
    }

    func testBookingEarlierToday() {
        let today = day(7, 10, hour: 9)
        let list = [booking("dinner", start: day(7, 10, hour: 19)), booking("lunch", start: day(7, 10, hour: 12))]
        XCTAssertEqual(OverviewModel.nextBooking(list, today: today)?.title, "lunch")
    }

    func testNextUpOrdersBySooner() {
        let today = day(7, 10, hour: 9)
        let items = OverviewModel.nextUp(todos: [todo("buy", due: day(7, 15))],
                                         reservations: [booking("flight", start: day(7, 12))], today: today)
        XCTAssertEqual(items.count, 2)
        if case .booking(let r) = items[0] { XCTAssertEqual(r.title, "flight") } else { XCTFail("booking first") }
        // Overdue to-do goes first.
        let overdue = OverviewModel.nextUp(todos: [todo("late", due: day(7, 1))],
                                           reservations: [booking("flight", start: day(7, 12))], today: today)
        if case .todo(let t) = overdue[0] { XCTAssertEqual(t.title, "late") } else { XCTFail("to-do first") }
        // Undated to-do after a booking; tie -> to-do first.
        let undated = OverviewModel.nextUp(todos: [todo("someday")],
                                           reservations: [booking("flight", start: day(7, 12))], today: today)
        if case .booking = undated[0] {} else { XCTFail("booking first") }
        let tie = OverviewModel.nextUp(todos: [todo("same", due: day(7, 12))],
                                       reservations: [booking("flight", start: day(7, 12))], today: today)
        if case .todo = tie[0] {} else { XCTFail("to-do first on a tie") }
        XCTAssertTrue(OverviewModel.nextUp(todos: [], reservations: [], today: today).isEmpty)
    }

    // MARK: counts

    func testProgressCounts() {
        let p = OverviewModel.progress(packing: [pack(true), pack(false), pack(true)],
                                       todos: [todo("a"), todo("b", done: true)], includesPacking: true)
        XCTAssertEqual(p.packingText, "Packing 2 of 3")
        XCTAssertEqual(p.todoText, "1 to-do open")
        let party = OverviewModel.progress(packing: [pack(true)], todos: [todo("a", done: true)], includesPacking: false)
        XCTAssertNil(party.packingText)
        XCTAssertEqual(party.todoText, "All to-dos done")
        XCTAssertTrue(OverviewModel.progress(packing: [], todos: [], includesPacking: true).isEmpty)
        XCTAssertEqual(OverviewModel.progress(packing: [], todos: [todo("a"), todo("b")], includesPacking: true).todoText,
                       "2 to-dos open")
    }

    // MARK: weather window

    private func window(depart: Date, ret: Date?, today: Date) -> OverviewModel.WeatherWindow {
        OverviewModel.weatherWindow(depart: depart, return: ret, now: today, windowDays: 16)
    }

    func testTripInsideWindowKeepsItsDates() {
        let w = window(depart: day(7, 12, hour: 15), ret: day(7, 15), today: day(7, 10, hour: 9))
        XCTAssertEqual(w.start, day(7, 12)); XCTAssertEqual(w.end, day(7, 15))
        XCTAssertFalse(w.isPast); XCTAssertFalse(w.tooFar)
    }

    func testTripInProgressStartsToday() {
        let w = window(depart: day(7, 8), ret: day(7, 12), today: day(7, 10, hour: 9))
        XCTAssertEqual(w.start, day(7, 10)); XCTAssertEqual(w.end, day(7, 12))
    }

    func testLongTripEndsAtWindowEdge() {
        let today = day(7, 10, hour: 9)
        let w = window(depart: day(7, 12), ret: day(8, 30), today: today)
        XCTAssertEqual(w.start, day(7, 12)); XCTAssertEqual(w.end, day(7, 26))
    }

    func testTooFarAndPast() {
        XCTAssertTrue(window(depart: day(9, 1), ret: day(9, 5), today: day(7, 10)).tooFar)
        XCTAssertFalse(window(depart: day(7, 26), ret: nil, today: day(7, 10)).tooFar)   // last day of the window
        let past = window(depart: day(6, 1, hour: 18), ret: day(6, 4), today: day(7, 10))
        XCTAssertTrue(past.isPast); XCTAssertFalse(past.tooFar)
        XCTAssertEqual(past.start, day(6, 1)); XCTAssertEqual(past.end, day(6, 4))
    }

    func testReturnTodayIsNotPastAndOneDayTrip() {
        let w = window(depart: day(7, 10, hour: 8), ret: day(7, 10, hour: 20), today: day(7, 10, hour: 23))
        XCTAssertFalse(w.isPast)
        XCTAssertEqual(w.start, day(7, 10)); XCTAssertEqual(w.end, day(7, 10))
        let single = window(depart: day(7, 12), ret: nil, today: day(7, 10))
        XCTAssertEqual(single.start, day(7, 12)); XCTAssertEqual(single.end, day(7, 12))
    }

    func testReturnBeforeDepartNeverGivesBackwardsRange() {
        let w = window(depart: day(7, 14), ret: day(7, 12), today: day(7, 10))
        XCTAssertEqual(w.start, day(7, 14)); XCTAssertEqual(w.end, day(7, 14))
    }
}
