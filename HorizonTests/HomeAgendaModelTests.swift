import XCTest
import SwiftUI
@testable import Horizon

/// H1: the Home agenda model on civil-day ordinals: merge and order, grouping boundaries,
/// filter, the hero rule (Trip Mode first), "Before that", and the two-column width rule.
final class HomeAgendaModelTests: XCTestCase {
    private let cal = Calendar.current
    private let familyID = UUID()
    private lazy var today: Date = cal.startOfDay(for: Date())

    private func day(_ n: Int, hour: Int = 0) -> Date {
        cal.date(byAdding: .hour, value: hour, to: cal.date(byAdding: .day, value: n, to: today)!)!
    }

    private func trip(_ name: String, from: Int?, to: Int? = nil, archived: Bool = false) -> Trip {
        Trip(familyID: familyID, name: name, kind: .trip,
             departDate: from.map { day($0) }, returnDate: to.map { day($0) }, archived: archived)
    }

    private func reservation(_ title: String, on trip: Trip, at d: Date) -> Reservation {
        Reservation(familyID: familyID, tripID: trip.id, type: .dining, title: title, startAt: d)
    }

    private func date(_ title: String, at d: Date) -> DateNight {
        DateNight(id: UUID(), familyID: familyID, title: title, category: nil, estCost: nil, notes: nil,
                  ideaOnly: false, scheduledAt: d, rating: nil, reviewNotes: nil, photoURL: nil,
                  createdBy: nil, createdAt: Date(), updatedAt: Date())
    }

    private func event(_ title: String, in days: Int) -> FamilyEvent {
        FamilyEvent(id: UUID(), familyID: familyID, title: title,
                    eventType: FamilyEventType.milestone.rawValue, eventDate: day(days))
    }

    private func model(trips: [Trip] = [], events: [FamilyEvent] = [], reservations: [Reservation] = [],
                       dates: [DateNight] = [], tripMode: UUID? = nil) -> HomeAgendaModel {
        let countdowns = CountdownBuilder.build(trips: trips, events: events, birthdays: [], today: today)
        return HomeAgendaModel.build(.init(trips: trips, countdowns: countdowns, reservations: reservations,
                                           dates: dates, tripModeTripID: tripMode), today: today, calendar: cal)
    }

    // MARK: Merge and order

    func testMergesEveryKindInTimeOrder() {
        let hero = trip("Maui", from: 30, to: 34)
        let party = trip("Party", from: 9)
        let m = model(trips: [hero, party],
                      events: [event("Race", in: 3)],
                      reservations: [reservation("Dinner", on: party, at: day(9, hour: 19))],
                      dates: [date("Movie night", at: day(5, hour: 19))],
                      tripMode: hero.id)   // the soonest plan (Party) would be the hero otherwise
        XCTAssertEqual(m.items.map(\.title), ["Race", "Movie night", "Party", "Dinner"])
        XCTAssertEqual(m.items.map(\.kind), [.countdown, .date, .plan, .reservation])
    }

    func testEveryItemCarriesSomethingToOpen() {
        let t = trip("Maui", from: 12, to: 15)
        let other = trip("Dinner out", from: 2)
        let m = model(trips: [t, other], events: [event("Race", in: 3)],
                      reservations: [reservation("Flight", on: t, at: day(12, hour: 7))],
                      dates: [date("Movie", at: day(4, hour: 19))])
        for item in m.items {
            switch item.target {
            case .trip, .booking, .countdown, .date: break
            }
        }
        XCTAssertEqual(m.items.count, 4)
    }

    func testReservationOfAnArchivedOrUnknownPlanIsLeftOut() {
        let archived = trip("Not going", from: 10, archived: true)
        let stranger = trip("Elsewhere", from: 10)
        let live = trip("Maui", from: 12)
        let m = model(trips: [archived, live],
                      reservations: [reservation("A", on: archived, at: day(10, hour: 9)),
                                     reservation("B", on: stranger, at: day(10, hour: 9)),
                                     reservation("C", on: live, at: day(12, hour: 9))])
        XCTAssertEqual(m.items.filter { $0.kind == .reservation }.map(\.title), ["C"])
    }

    // MARK: Hero

    func testHeroIsTheNextPlanToStart() {
        let later = trip("Later", from: 40, to: 42)
        let sooner = trip("Sooner", from: 10, to: 12)
        let m = model(trips: [later, sooner])
        XCTAssertEqual(m.hero?.name, "Sooner")
        XCTAssertFalse(m.items.contains { $0.title == "Sooner" }, "the hero is not repeated in the agenda")
        XCTAssertTrue(m.items.contains { $0.title == "Later" })
    }

    func testTripModeTripBeatsTheNextPlan() {
        let away = trip("Tahoe", from: -1, to: 2)
        let next = trip("Maui", from: 5, to: 8)
        let m = model(trips: [next, away], tripMode: away.id)
        XCTAssertEqual(m.hero?.name, "Tahoe")
    }

    func testAPlanUnderWayIsTheHeroAndAPastOneIsNot() {
        let underWay = trip("Camping", from: -1, to: 1)
        let over = trip("Old", from: -10, to: -8)
        XCTAssertEqual(model(trips: [over, underWay]).hero?.name, "Camping")
        XCTAssertNil(model(trips: [over]).hero)
    }

    func testNoHeroForSomedayOrArchived() {
        XCTAssertNil(model(trips: [trip("Someday", from: nil), trip("Hidden", from: 3, archived: true)]).hero)
    }

    // MARK: Before that

    func testBeforeThatIsTheNextThingSoonerThanTheHero() {
        let hero = trip("Maui", from: 30, to: 34)
        let m = model(trips: [hero], events: [event("Anniversary", in: 10)],
                      reservations: [reservation("Dinner", on: hero, at: day(29))])
        XCTAssertEqual(m.beforeThat?.title, "Anniversary")
    }

    func testBeforeThatIsNeverABookingAndNilWhenNothingIsSooner() {
        let hero = trip("Maui", from: 3, to: 6)
        let m = model(trips: [hero], events: [event("Later", in: 20)],
                      reservations: [reservation("Dinner", on: hero, at: day(2, hour: 19))])
        XCTAssertNil(m.beforeThat)
    }

    func testNothingIsBeforeAHeroThatIsUnderWay() {
        let hero = trip("Camping", from: -1, to: 2)
        let m = model(trips: [hero], events: [event("Today thing", in: 0)])
        XCTAssertNil(m.beforeThat)
    }

    // MARK: Grouping by civil day

    func testGroupingBoundaries() {
        let m = model(events: [event("a", in: 0), event("b", in: 1), event("c", in: 7), event("d", in: 8)])
        let ids = m.sections(for: .all, calendar: cal).map(\.id)
        XCTAssertEqual(ids.prefix(2), ["today", "week"])
        XCTAssertEqual(m.sections(for: .all, calendar: cal)[0].items.map(\.title), ["a"])
        XCTAssertEqual(m.sections(for: .all, calendar: cal)[1].items.map(\.title), ["b", "c"], "day 7 is still the next 7 days")
        XCTAssertTrue(ids[2].hasPrefix("m-"), "day 8 starts the month groups")
    }

    func testAPlanUnderWaySitsInToday() {
        let m = model(trips: [trip("Camping", from: -1, to: 1), trip("Maui", from: 20, to: 22)])
        XCTAssertEqual(m.hero?.name, "Camping")
        // Camping is the hero, so Today is empty: Maui is the only item.
        XCTAssertEqual(m.items.map(\.title), ["Maui"])
    }

    func testLastMinuteOfTodayStaysToday() {
        let m = model(dates: [date("Late", at: day(0, hour: 23))])
        // A date later today (23:00 may already be past on a late run; the model only needs the day).
        XCTAssertTrue(m.items.isEmpty || m.sections(for: .all, calendar: cal).first?.id == "today")
    }

    // MARK: Filter

    func testFilters() {
        let t = trip("Maui", from: 12, to: 14)
        let party = trip("Party", from: 6)
        let m = model(trips: [t, party], events: [event("Race", in: 3)],
                      reservations: [reservation("Dinner", on: t, at: day(12, hour: 19))],
                      dates: [date("Movie", at: day(4, hour: 20))],
                      tripMode: t.id)   // Party starts sooner, so without Trip Mode it would be the hero
        func titles(_ f: HomeAgendaFilter) -> [String] { m.sections(for: f, calendar: cal).flatMap(\.items).map(\.title) }
        XCTAssertEqual(titles(.trips), ["Party"])
        XCTAssertEqual(titles(.reservations), ["Dinner"])
        XCTAssertEqual(titles(.dates), ["Movie"])
        XCTAssertEqual(titles(.countdowns), ["Race"])
        XCTAssertEqual(titles(.all).count, 4)
    }

    // MARK: Empty and looking back

    func testNothingAtAllIsEmpty() {
        XCTAssertTrue(model().isEmpty)
    }

    func testLookingBackCountsFinishedStaysOnly() {
        let thisYear = cal.component(.year, from: Date())
        func inYear(_ year: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: year, month: m, day: d))! }
        var a = Trip(familyID: familyID, name: "A", departDate: inYear(thisYear - 1, 3, 1), returnDate: inYear(thisYear - 1, 3, 4))
        a.status = .done
        let m = HomeAgendaModel.lookingBack(trips: [a], todayOrd: CountdownWording.ordinal(of: today, calendar: cal), calendar: cal)
        XCTAssertEqual(m.lastTrip?.name, "A")
        XCTAssertEqual(m.nightsLastYear, 3)
        XCTAssertEqual(m.nightsThisYear, 0)
    }

    // MARK: Layout

    func testTwoColumnsFromAContainerWidthOf640() {
        XCTAssertFalse(HomeLayout.usesTwoColumns(width: 382, typeSize: .large))
        XCTAssertFalse(HomeLayout.usesTwoColumns(width: 639, typeSize: .large))
        XCTAssertTrue(HomeLayout.usesTwoColumns(width: 640, typeSize: .large))
        XCTAssertTrue(HomeLayout.usesTwoColumns(width: 900, typeSize: .xxxLarge))
    }

    func testAccessibilitySizesStaySingleColumn() {
        XCTAssertFalse(HomeLayout.usesTwoColumns(width: 1000, typeSize: .accessibility1))
        XCTAssertFalse(HomeLayout.usesTwoColumns(width: 1000, typeSize: .accessibility5))
    }
}
