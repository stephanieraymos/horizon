import XCTest
@testable import Horizon

/// T3: the Itinerary tab's pure rules. Everything here is display: nothing is rewritten.
final class ItineraryDisplayTests: XCTestCase {
    private let family = UUID(), trip = UUID()
    private var cal: Calendar { Calendar.current }

    private func day(_ d: Int) -> Date { cal.date(from: DateComponents(year: 2027, month: 7, day: d))! }
    private func act(_ title: String, _ time: String? = nil, notes: String? = nil, res: UUID? = nil,
                     sort: Int? = nil) -> ItineraryActivity {
        ItineraryActivity(time: time, title: title, notes: notes, reservationID: res, sort: sort)
    }
    private func entries(_ acts: [ItineraryActivity]) -> [ItineraryEntry] {
        let dayID = UUID()
        return acts.map { ItineraryEntry(activity: $0, dayID: dayID) }
    }

    // MARK: meals

    func testMealPrefixParse() {
        XCTAssertEqual(ItineraryDisplay.meal(in: "Breakfast: Black Bear Diner"),
                       ParsedMeal(slot: .breakfast, dish: "Black Bear Diner"))
        XCTAssertEqual(ItineraryDisplay.meal(in: "  lunch:tacos")?.slot, .lunch)
        XCTAssertEqual(ItineraryDisplay.meal(in: "DINNER: ")?.dish, "")
        XCTAssertNil(ItineraryDisplay.meal(in: "Lunch"))             // no colon: not a meal slot
        XCTAssertNil(ItineraryDisplay.meal(in: "Late breakfast: x")) // prefix only
    }

    func testSameAsYesterdayNotes() {
        XCTAssertTrue(ItineraryDisplay.isSameAsAnotherDay("Same as yesterday"))
        XCTAssertTrue(ItineraryDisplay.isSameAsAnotherDay("same as tomorrow, but later"))
        XCTAssertFalse(ItineraryDisplay.isSameAsAnotherDay("Ask for a window seat"))
        XCTAssertFalse(ItineraryDisplay.isSameAsAnotherDay(nil))
    }

    func testUntimedMealsSortAtMealtimes() {
        let d = ItineraryDay(tripID: trip, dayDate: day(14), activities: [
            act("Dinner: Pier"), act("Hike", "09:00"), act("Breakfast: Diner"), act("Lunch: Tacos")])
        let titles = ItineraryDisplay.timeline(days: [d])[0].entries.map(\.activity.title)
        XCTAssertEqual(titles, ["Breakfast: Diner", "Hike", "Lunch: Tacos", "Dinner: Pier"])
    }

    // MARK: one row per date

    func testRowsSharingADateMergeIntoOneGroup() {
        let a = ItineraryDay(tripID: trip, dayDate: day(21), activities: [act("Hike", "09:00")])
        let b = ItineraryDay(tripID: trip, dayDate: cal.date(byAdding: .hour, value: 5, to: day(21))!,
                             activities: [act("Lunch: Tacos", "12:00")])
        let c = ItineraryDay(tripID: trip, dayDate: day(23), activities: [act("Drive", "10:00")])
        let groups = ItineraryDisplay.timeline(days: [c, a, b])
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].entries.map(\.activity.title), ["Hike", "Lunch: Tacos"])
        XCTAssertEqual(Set(groups[0].entries.map(\.dayID)).count, 2, "stored rows are untouched, only merged on screen")
    }

    func testManualSortWins() {
        let d = ItineraryDay(tripID: trip, dayDate: day(14), activities: [
            act("B", "09:00", sort: 1), act("A", "10:00", sort: 0)])
        XCTAssertEqual(ItineraryDisplay.timeline(days: [d])[0].entries.map(\.activity.title), ["A", "B"])
    }

    // MARK: hidden hand-typed duplicate

    func testTypedCheckInAtTheBookingTimeIsHidden() {
        let res = UUID()
        let es = entries([act("Check-in: Lakeside Inn", "3:00 PM", res: res), act("Check-in", "15:00"),
                          act("Check in", "3:00 PM")])
        let out = ItineraryDisplay.rows(for: es, reservations: [])
        XCTAssertEqual(out.rows.map(\.title), ["Check-in: Lakeside Inn"])
        XCTAssertEqual(out.hidden, 2)
    }

    func testDifferentTimeOrDifferentTextIsKept() {
        let res = UUID()
        let es = entries([act("Check-in: Lakeside Inn", "3:00 PM", res: res),
                          act("Check-in", "4:00 PM"),               // other time
                          act("Check-in: Hilton", "3:00 PM"),       // other place typed by hand
                          act("Check-in", nil),                      // no time
                          act("Early check-in", "3:00 PM")])
        let out = ItineraryDisplay.rows(for: es, reservations: [])
        XCTAssertEqual(out.hidden, 0)
        XCTAssertEqual(out.rows.count, 5)
    }

    func testOnlyCheckInAndOutAreHidden() {
        let res = UUID()
        let es = entries([act("Starts: Dinner", "7:00 PM", res: res), act("Starts", "19:00")])
        XCTAssertEqual(ItineraryDisplay.rows(for: es, reservations: []).hidden, 0)
    }

    func testTypedRowWithABookingLinkIsNeverHidden() {
        let a = act("Check-in: Inn", "3:00 PM", res: UUID()), b = act("Check-in", "3:00 PM", res: UUID())
        XCTAssertFalse(ItineraryDisplay.isHiddenDuplicate(b, of: a))
    }

    // MARK: sibling collapse

    func testSiblingBookingsFoldToOneRow() {
        let place = UUID()
        let start = day(14), end = day(16)
        let e = Reservation(familyID: family, tripID: trip, type: .lodging, title: "Tent E", startAt: start, endAt: end, placeID: place)
        let f = Reservation(familyID: family, tripID: trip, type: .lodging, title: "Tent F", startAt: start, endAt: end, placeID: place)
        let es = entries([act("Check-in: Tent E", "3:00 PM", res: e.id), act("Check-in: Tent F", "3:00 PM", res: f.id)])
        let out = ItineraryDisplay.rows(for: es, reservations: [e, f])
        XCTAssertEqual(out.rows.count, 1)
        XCTAssertEqual(out.rows[0].title, "Check-in: Tent E + Tent F")
        XCTAssertEqual(out.rows[0].allEntries.count, 2)
    }

    func testSameNameSiblingsShowACount() {
        let place = UUID()
        let mk = { Reservation(familyID: self.family, tripID: self.trip, type: .lodging, title: "Suites",
                               startAt: self.day(14), endAt: self.day(16), placeID: place) }
        let a = mk(), b = mk()
        let es = entries([act("Check-in: Suites", "3:00 PM", res: a.id), act("Check-in: Suites", "3:00 PM", res: b.id)])
        XCTAssertEqual(ItineraryDisplay.rows(for: es, reservations: [a, b]).rows.map(\.title), ["Check-in: Suites (2)"])
    }

    func testNonSiblingsAndUnknownReservationsStaySeparate() {
        let a = Reservation(familyID: family, tripID: trip, type: .lodging, title: "A", startAt: day(14), endAt: day(16), placeID: UUID())
        let b = Reservation(familyID: family, tripID: trip, type: .lodging, title: "B", startAt: day(14), endAt: day(16), placeID: UUID())
        let es = entries([act("Check-in: A", "3:00 PM", res: a.id), act("Check-in: B", "3:00 PM", res: b.id)])
        XCTAssertEqual(ItineraryDisplay.rows(for: es, reservations: [a, b]).rows.count, 2)
        XCTAssertEqual(ItineraryDisplay.rows(for: es, reservations: []).rows.count, 2)
    }

    func testMealRowTitleAndSlot() {
        let out = ItineraryDisplay.rows(for: entries([act("Dinner: Pier", "6:30 PM"), act("Breakfast: ")]), reservations: [])
        XCTAssertEqual(out.rows.map(\.title), ["Pier", "Breakfast"])
        XCTAssertEqual(out.rows.map { $0.meal?.slot }, [MealSlot.dinner, MealSlot.breakfast])
    }

    // MARK: day maths on keys

    func testShiftedMovesByCivilDays() {
        let d = ItineraryDisplay.key(of: day(14))
        XCTAssertEqual(ItineraryDisplay.key(of: ItineraryDisplay.shifted(day(14), byDays: 1)), d + 1)
        XCTAssertEqual(ItineraryDisplay.key(of: ItineraryDisplay.shifted(day(14), byDays: -1)), d - 1)
        // Across a month end.
        let jul31 = cal.date(from: DateComponents(year: 2027, month: 7, day: 31))!
        XCTAssertEqual(cal.component(.day, from: ItineraryDisplay.shifted(jul31, byDays: 1)), 1)
    }

    func testMoveTargetsAreTripDaysPlusExistingMinusCurrent() {
        let targets = ItineraryDisplay.moveTargets(tripStart: day(14), tripEnd: day(16),
                                                   existing: [day(16), day(20)], excluding: day(15))
        XCTAssertEqual(targets.map { cal.component(.day, from: $0) }, [14, 16, 20])
    }

    func testMoveTargetsWithoutDatesAreJustExisting() {
        let targets = ItineraryDisplay.moveTargets(tripStart: nil, tripEnd: nil, existing: [day(3), day(4)], excluding: day(3))
        XCTAssertEqual(targets.map { cal.component(.day, from: $0) }, [4])
    }

    func testTripDaysCapAndOrder() {
        XCTAssertEqual(ItineraryDisplay.tripDays(start: day(14), end: day(16)).count, 3)
        XCTAssertEqual(ItineraryDisplay.tripDays(start: day(14), end: nil).count, 1)
        XCTAssertEqual(ItineraryDisplay.tripDays(start: day(14), end: day(10)).count, 1)
        XCTAssertTrue(ItineraryDisplay.tripDays(start: nil, end: nil).isEmpty)
        let far = cal.date(from: DateComponents(year: 2030, month: 1, day: 1))!
        XCTAssertEqual(ItineraryDisplay.tripDays(start: day(14), end: far, limit: 60).count, 60)
    }

    func testDayNumber() {
        XCTAssertEqual(ItineraryDisplay.dayNumber(of: day(14), tripStart: day(14)), 1)
        XCTAssertEqual(ItineraryDisplay.dayNumber(of: day(16), tripStart: day(14)), 3)
        XCTAssertNil(ItineraryDisplay.dayNumber(of: day(13), tripStart: day(14)))
        XCTAssertNil(ItineraryDisplay.dayNumber(of: day(13), tripStart: nil))
    }

    func testPlansAddEmptyTripDaysOnlyWhenThereIsAnItinerary() {
        let d = ItineraryDay(tripID: trip, dayDate: day(15), activities: [act("Hike", "09:00")])
        let groups = ItineraryDisplay.timeline(days: [d])
        let plans = ItineraryDisplay.plans(groups: groups, reservations: [], tripStart: day(14), tripEnd: day(16))
        XCTAssertEqual(plans.map { cal.component(.day, from: $0.date) }, [14, 15, 16])
        XCTAssertEqual(plans.map(\.rows.count), [0, 1, 0])
        XCTAssertTrue(ItineraryDisplay.plans(groups: [], reservations: [], tripStart: day(14), tripEnd: day(16)).isEmpty)
        // A long trip draws only the days that have something.
        let long = ItineraryDisplay.plans(groups: groups, reservations: [], tripStart: day(1), tripEnd: cal.date(byAdding: .day, value: 60, to: day(1)))
        XCTAssertEqual(long.count, 1)
    }

    // MARK: copy and write payloads

    func testCopyIsAFreshUnlinkedRowAndMealNotesSayWhere() {
        var a = act("Breakfast: Diner", "8:00 AM", notes: "Window table", res: UUID(), sort: 3)
        a.done = true; a.costCents = 1200; a.locationName = "Main St"
        let tomorrow = ItineraryDisplay.copy(of: a, dayOffset: 1)
        XCTAssertNotEqual(tomorrow.id, a.id)
        XCTAssertNil(tomorrow.reservationID); XCTAssertNil(tomorrow.sort); XCTAssertNil(tomorrow.done); XCTAssertNil(tomorrow.costCents)
        XCTAssertEqual(tomorrow.notes, "Same as yesterday")
        XCTAssertEqual(ItineraryDisplay.copy(of: a, dayOffset: -1).notes, "Same as tomorrow")
        XCTAssertEqual(tomorrow.locationName, "Main St")
        let plain = ItineraryDisplay.copy(of: act("Hike", "9:00 AM", notes: "Bring water"), dayOffset: 1)
        XCTAssertEqual(plain.notes, "Bring water")
    }

    func testDoneToggleKeepsEveryOtherField() throws {
        let res = UUID()
        var a = act("Check-in: Inn", "3:00 PM", notes: "n", res: res, sort: 2)
        a.locationName = "L"; a.mapsURL = "https://m"; a.costCents = 500
        var toggled = a
        toggled.done = !(toggled.done ?? false)
        let back = try JSONDecoder().decode(ItineraryActivity.self, from: JSONEncoder().encode(toggled))
        XCTAssertEqual(back.done, true)
        XCTAssertEqual(back.reservationID, res); XCTAssertEqual(back.sort, 2); XCTAssertEqual(back.costCents, 500)
        XCTAssertEqual(back.locationName, "L"); XCTAssertEqual(back.mapsURL, "https://m"); XCTAssertEqual(back.id, a.id)
    }

    // MARK: ticking in place

    func testSettingDoneChangesOnlyThatActivityInPlace() {
        let a = act("Hike", "9:00 AM", sort: 0), b = act("Lunch", "12:00 PM", sort: 1)
        let row = ItineraryDay(tripID: trip, dayDate: day(1), activities: [a, b])
        let dup = ItineraryDay(tripID: trip, dayDate: day(1), activities: [act("Other")])
        let result = ItineraryEdit.settingDone(in: [row, dup], activityID: a.id, done: true)
        XCTAssertEqual(result?.affected, [row.id])
        XCTAssertEqual(result?.days[0].activities.map(\.title), ["Hike", "Lunch"])   // position kept
        XCTAssertEqual(result?.days[0].activities[0].done, true)
        XCTAssertEqual(result?.days[0].activities[0].sort, 0)
        XCTAssertEqual(result?.days[1], dup)                                          // duplicate row untouched
    }

    func testSettingDoneNilFlipsAndNoOpsWhenAlreadyThere() {
        var a = act("Hike")
        let row = ItineraryDay(tripID: trip, dayDate: day(1), activities: [a])
        XCTAssertEqual(ItineraryEdit.settingDone(in: [row], activityID: a.id, done: nil)?.days[0].activities[0].done, true)
        a.done = true
        let ticked = ItineraryDay(id: row.id, tripID: trip, dayDate: day(1), activities: [a])
        XCTAssertNil(ItineraryEdit.settingDone(in: [ticked], activityID: a.id, done: true))
        XCTAssertEqual(ItineraryEdit.settingDone(in: [ticked], activityID: a.id, done: nil)?.days[0].activities[0].done, false)
        XCTAssertNil(ItineraryEdit.settingDone(in: [row], activityID: UUID(), done: true))
    }
}
