import Foundation
import SwiftUI

/// What the Home agenda chips filter by (redesign H1).
enum HomeAgendaFilter: String, CaseIterable, Identifiable {
    case all, trips, reservations, dates, countdowns

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:          "All"
        case .trips:        "Trips"
        case .reservations: "Reservations"
        case .dates:        "Dates"
        case .countdowns:   "Countdowns"
        }
    }
}

/// One row of the Home agenda. Every row carries what it opens (`target`), so no row can be inert.
struct HomeAgendaItem: Identifiable, Equatable {
    enum Kind: Equatable { case plan, reservation, date, countdown }

    /// What a tap opens. A reservation opens its booking detail (H2); a date opens its read view;
    /// a countdown or a People birthday opens its detail; a plan opens the plan.
    enum Target: Equatable {
        case trip(Trip)
        case booking(Reservation, Trip)
        case countdown(CountdownRoute)
        case date(DateNight)
    }

    let id: String
    let kind: Kind
    let title: String
    /// Second line: trip name, first stop, place, or length.
    let detail: String?
    /// "Sat, Sep 27 · 7:30 PM" style when-line.
    let whenText: String
    let symbol: String
    let dataKind: DataKind
    /// Civil days from today to the start (negative while a plan is under way).
    let daysAway: Int
    let moment: Date
    let wording: CountdownWording.Result
    let target: Target

    /// Where the row sorts and groups: a plan under way sits on today.
    var sortDay: Int { max(daysAway, 0) }

    func matches(_ filter: HomeAgendaFilter) -> Bool {
        switch filter {
        case .all:          true
        case .trips:        kind == .plan
        case .reservations: kind == .reservation
        case .dates:        kind == .date
        case .countdowns:   kind == .countdown
        }
    }
}

struct HomeAgendaSection: Identifiable, Equatable {
    let id: String
    let title: String
    let items: [HomeAgendaItem]
}

/// Last trip and nights-away totals for the "Looking back" rail.
struct HomeLookingBack: Equatable {
    var lastTrip: Trip?
    var nightsThisYear: Int
    var nightsLastYear: Int
    var tripsThisYear: Int

    var hasAnything: Bool { lastTrip != nil || nightsThisYear > 0 || nightsLastYear > 0 }
}

/// Everything Home shows, derived purely from the stores' values (no store, no network),
/// on civil-day ordinals so no `Date` is compared with `>=` / `<=`.
struct HomeAgendaModel {
    struct Input {
        var trips: [Trip]
        /// `CountdownBuilder.build` output: plans, countdown rows, People birthdays.
        var countdowns: [Countdown]
        var reservations: [Reservation]
        /// Scheduled (not idea) dates from now on.
        var dates: [DateNight]
        /// The plan Trip Mode says she is on, if any.
        var tripModeTripID: UUID?
    }

    let hero: Trip?
    /// The next thing that happens before the hero (never a reservation); nil when nothing is sooner.
    let beforeThat: HomeAgendaItem?
    /// Every agenda item, soonest first, the hero excluded.
    let items: [HomeAgendaItem]
    let lookingBack: HomeLookingBack
    /// Civil-day ordinal of today the model was built for.
    let todayOrdinal: Int

    var isEmpty: Bool { hero == nil && items.isEmpty }

    func sections(for filter: HomeAgendaFilter, calendar: Calendar = .current) -> [HomeAgendaSection] {
        var out: [HomeAgendaSection] = []
        for item in items where item.matches(filter) {
            let key: (id: String, title: String)
            switch item.sortDay {
            case 0:      key = ("today", "Today")
            case 1...7:  key = ("week", "Next 7 days")
            default:
                let c = calendar.dateComponents([.year, .month], from: item.moment)
                key = ("m-\(c.year ?? 0)-\(c.month ?? 0)",
                       item.moment.formatted(.dateTime.month(.wide).year()))
            }
            if let last = out.last, last.id == key.id {
                out[out.count - 1] = HomeAgendaSection(id: last.id, title: last.title, items: last.items + [item])
            } else {
                out.append(HomeAgendaSection(id: key.id, title: key.title, items: [item]))
            }
        }
        return out
    }

    // MARK: Building

    static func build(_ input: Input, today: Date = Date(), calendar: Calendar = .current) -> HomeAgendaModel {
        let todayOrd = CountdownWording.ordinal(of: today, calendar: calendar)
        func ord(_ d: Date) -> Int { CountdownWording.ordinal(of: d, calendar: calendar) }

        let live = input.trips.filter { !$0.archived }
        let hero = heroTrip(trips: live, tripModeTripID: input.tripModeTripID, todayOrd: todayOrd, calendar: calendar)

        var items: [HomeAgendaItem] = []

        for c in input.countdowns {
            switch c.source {
            case .plan(let trip):
                if trip.id == hero?.id { continue }
                items.append(HomeAgendaItem(
                    id: c.id, kind: .plan, title: c.title, detail: c.detail,
                    whenText: whenText(c.date, time: c.time), symbol: c.systemImage, dataKind: .itinerary,
                    daysAway: c.daysAway, moment: c.moment, wording: tripWording(trip, todayOrd: todayOrd, calendar: calendar),
                    target: .trip(trip)))
            case .countdown(let e):
                items.append(HomeAgendaItem(
                    id: c.id, kind: .countdown, title: c.title, detail: c.detail,
                    whenText: whenText(c.date, time: c.time), symbol: c.systemImage, dataKind: .countdown,
                    daysAway: c.daysAway, moment: c.moment,
                    wording: CountdownWording.describe(daysAway: c.daysAway, daysLeft: nil),
                    target: .countdown(.countdown(e))))
            case .birthday(let e):
                items.append(HomeAgendaItem(
                    id: c.id, kind: .countdown, title: c.title, detail: c.detail,
                    whenText: whenText(c.date, time: c.time), symbol: c.systemImage, dataKind: .countdown,
                    daysAway: c.daysAway, moment: c.moment,
                    wording: CountdownWording.describe(daysAway: c.daysAway, daysLeft: nil),
                    target: .countdown(.birthday(e))))
            }
        }

        // A reservation opens its plan, so one whose plan is gone or "not going" is left out.
        let tripsByID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for r in input.reservations {
            guard let start = r.startAt, let trip = tripsByID[r.tripID] else { continue }
            let away = ord(start) - todayOrd
            guard away >= 0 else { continue }
            items.append(HomeAgendaItem(
                id: "res-\(r.id.uuidString)", kind: .reservation,
                title: r.title.isEmpty ? r.type.label : r.title, detail: trip.name,
                whenText: start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()),
                symbol: r.type.systemImage, dataKind: .booking, daysAway: away, moment: start,
                wording: CountdownWording.describe(daysAway: away, daysLeft: nil), target: .booking(r, trip)))
        }

        for d in input.dates where !d.ideaOnly {
            guard let at = d.scheduledAt else { continue }
            let away = ord(at) - todayOrd
            guard away >= 0 else { continue }
            items.append(HomeAgendaItem(
                id: "date-\(d.id.uuidString)", kind: .date, title: d.title, detail: d.primaryLocationName,
                whenText: at.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()),
                symbol: "heart", dataKind: .date, daysAway: away, moment: at,
                wording: CountdownWording.describe(daysAway: away, daysLeft: nil), target: .date(d)))
        }

        items.sort { a, b in
            if a.sortDay != b.sortDay { return a.sortDay < b.sortDay }
            // A plan under way leads its day.
            let aLive = a.daysAway < 0, bLive = b.daysAway < 0
            if aLive != bLive { return aLive }
            if a.moment != b.moment { return a.moment < b.moment }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }

        var before: HomeAgendaItem?
        if let hero, let start = hero.departDate {
            let heroDay = max(ord(start) - todayOrd, 0)
            if heroDay > 0 {
                before = items.first { $0.kind != .reservation && $0.sortDay < heroDay }
            }
        }

        return HomeAgendaModel(hero: hero, beforeThat: before, items: items,
                               lookingBack: lookingBack(trips: live, todayOrd: todayOrd, calendar: calendar),
                               todayOrdinal: todayOrd)
    }

    /// Trip Mode's plan while she is away, else the next plan to start (or the one under way).
    static func heroTrip(trips: [Trip], tripModeTripID: UUID?, todayOrd: Int, calendar: Calendar) -> Trip? {
        if let id = tripModeTripID, let trip = trips.first(where: { $0.id == id }) { return trip }
        return trips
            .filter { t in
                guard let start = t.departDate else { return false }
                let end = t.returnDate ?? start
                return CountdownWording.ordinal(of: end, calendar: calendar) >= todayOrd
            }
            .sorted { a, b in
                guard let x = a.departDate, let y = b.departDate else { return false }
                return x < y
            }
            .first
    }

    static func tripWording(_ trip: Trip, todayOrd: Int, calendar: Calendar) -> CountdownWording.Result {
        CountdownWording.describe(
            today: todayOrd,
            start: trip.departDate.map { CountdownWording.ordinal(of: $0, calendar: calendar) },
            end: trip.returnDate.map { CountdownWording.ordinal(of: $0, calendar: calendar) })
    }

    static func lookingBack(trips: [Trip], todayOrd: Int, calendar: Calendar) -> HomeLookingBack {
        let thisYear = calendar.component(.year, from: Date())
        func lastDay(_ t: Trip) -> Int? {
            (t.returnDate ?? t.departDate).map { CountdownWording.ordinal(of: $0, calendar: calendar) }
        }
        let finished = trips.filter { t in
            guard t.departDate != nil, let end = lastDay(t) else { return false }
            return end < todayOrd
        }
        let last = finished.max { a, b in
            (lastDay(a) ?? 0) < (lastDay(b) ?? 0)
        }
        func nights(in year: Int) -> (nights: Int, trips: Int) {
            var total = 0, count = 0
            for t in finished where t.staysOvernight {
                guard let depart = t.departDate, calendar.component(.year, from: depart) == year,
                      let n = t.nights, n > 0 else { continue }
                total += n; count += 1
            }
            return (total, count)
        }
        let now = nights(in: thisYear)
        return HomeLookingBack(lastTrip: last, nightsThisYear: now.nights,
                               nightsLastYear: nights(in: thisYear - 1).nights, tripsThisYear: now.trips)
    }

    private static func whenText(_ day: Date, time: String?) -> String {
        let d = day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        if let t = TimeOfDay.label(time) { return "\(d) · \(t)" }
        return d
    }
}

/// Home's layout rule, on the container's own width (never the device).
enum HomeLayout {
    /// Two columns from this container width.
    static let twoColumnWidth: CGFloat = 640
    static let singleColumnMax: CGFloat = 672
    static let doubleColumnMax: CGFloat = 1100

    static func usesTwoColumns(width: CGFloat, typeSize: DynamicTypeSize) -> Bool {
        width >= twoColumnWidth && typeSize < .accessibility1
    }
}
