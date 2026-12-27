import Foundation

/// One row of the Overview tab's "Next up" card: the next open to-do or the next booking.
enum OverviewNextUpItem: Hashable, Identifiable {
    case todo(TripTodo)
    case booking(Reservation)

    var id: UUID {
        switch self {
        case .todo(let t): t.id
        case .booking(let r): r.id
        }
    }
}

/// Plain counts under the Next up card: no trend, no percentage.
struct OverviewProgress: Equatable {
    var packed = 0
    var packingTotal = 0
    var openTodos = 0
    var todoTotal = 0

    /// "Packing 3 of 10"; nil when the plan has no packing items (or does not pack).
    var packingText: String? {
        packingTotal > 0 ? "Packing \(packed) of \(packingTotal)" : nil
    }

    /// "2 to-dos open" / "All to-dos done"; nil when there are no to-dos.
    var todoText: String? {
        guard todoTotal > 0 else { return nil }
        if openTodos == 0 { return "All to-dos done" }
        return "\(openTodos) \(openTodos == 1 ? "to-do" : "to-dos") open"
    }

    var isEmpty: Bool { packingText == nil && todoText == nil }
}

/// Pure rules for the Overview tab: which row is "next", the counts, and the weather day window.
/// Day maths is on civil-day ordinals (`ItineraryDisplay.key`), never a `Date` comparison.
enum OverviewModel {
    // MARK: Next up

    /// The open to-do to do next: dated ones first by due day (overdue sorts first on its own),
    /// then undated by their list order. Nil when nothing is open.
    static func nextTodo(_ todos: [TripTodo], calendar: Calendar = .current) -> TripTodo? {
        let open = todos.filter { !$0.done }
        func order(_ a: TripTodo, _ b: TripTodo) -> Bool {
            let ka = a.dueDate.map { ItineraryDisplay.key(of: $0, calendar: calendar) } ?? Int.max
            let kb = b.dueDate.map { ItineraryDisplay.key(of: $0, calendar: calendar) } ?? Int.max
            if ka != kb { return ka < kb }
            if a.sort != b.sort { return a.sort < b.sort }
            return a.id.uuidString < b.id.uuidString
        }
        return open.min(by: order)
    }

    /// The next booking that has not finished: starts today or later, or is still running today.
    /// Bookings without a start time are skipped (they have no place in time).
    static func nextBooking(_ reservations: [Reservation], today: Date, calendar: Calendar = .current) -> Reservation? {
        let todayKey = ItineraryDisplay.key(of: today, calendar: calendar)
        func startKey(_ r: Reservation) -> Int? {
            r.startAt.map { ItineraryDisplay.key(of: $0, calendar: calendar) }
        }
        let upcoming = reservations.filter { r in
            guard let start = startKey(r) else { return false }
            if start >= todayKey { return true }
            if let end = r.endAt { return ItineraryDisplay.key(of: end, calendar: calendar) >= todayKey }
            return false
        }
        func order(_ a: Reservation, _ b: Reservation) -> Bool {
            let ka = max(startKey(a) ?? Int.max, todayKey), kb = max(startKey(b) ?? Int.max, todayKey)
            if ka != kb { return ka < kb }
            let ta = a.startAt?.timeIntervalSinceReferenceDate ?? 0
            let tb = b.startAt?.timeIntervalSinceReferenceDate ?? 0
            if ta != tb { return ta < tb }
            if a.sort != b.sort { return a.sort < b.sort }
            return a.id.uuidString < b.id.uuidString
        }
        return upcoming.min(by: order)
    }

    /// The card's rows: the next to-do and the next booking, the sooner first (an undated to-do
    /// goes after a booking; on a tie the to-do goes first).
    static func nextUp(todos: [TripTodo], reservations: [Reservation], today: Date,
                       calendar: Calendar = .current) -> [OverviewNextUpItem] {
        var out: [(key: Int, item: OverviewNextUpItem)] = []
        if let t = nextTodo(todos, calendar: calendar) {
            let key = t.dueDate.map { ItineraryDisplay.key(of: $0, calendar: calendar) } ?? Int.max
            out.append((key, .todo(t)))
        }
        if let r = nextBooking(reservations, today: today, calendar: calendar) {
            let todayKey = ItineraryDisplay.key(of: today, calendar: calendar)
            let key = max(r.startAt.map { ItineraryDisplay.key(of: $0, calendar: calendar) } ?? todayKey, todayKey)
            out.append((key, .booking(r)))
        }
        // Stable: `sorted` is not guaranteed stable, so break ties by position.
        let indexed = out.enumerated().sorted { a, b in
            a.element.key != b.element.key ? a.element.key < b.element.key : a.offset < b.offset
        }
        return indexed.map(\.element.item)
    }

    /// True when a dated, open to-do is due on a day before `today`.
    static func isOverdue(_ todo: TripTodo, today: Date, calendar: Calendar = .current) -> Bool {
        guard !todo.done, let due = todo.dueDate else { return false }
        return ItineraryDisplay.key(of: due, calendar: calendar) < ItineraryDisplay.key(of: today, calendar: calendar)
    }

    // MARK: Counts

    static func progress(packing: [PackingItem], todos: [TripTodo], includesPacking: Bool) -> OverviewProgress {
        OverviewProgress(
            packed: includesPacking ? packing.filter(\.checked).count : 0,
            packingTotal: includesPacking ? packing.count : 0,
            openTodos: todos.filter { !$0.done }.count,
            todoTotal: todos.count)
    }

    // MARK: Weather window

    /// The days the forecast (or, for a finished trip, the history) covers.
    struct WeatherWindow: Equatable {
        var start: Date
        var end: Date
        var isPast: Bool
        /// The trip starts beyond the forecast horizon (and is not over): no request is made.
        var tooFar: Bool
    }

    /// Clamp the trip's days to [today, today + `windowDays`] for a forecast; a finished trip
    /// keeps its own dates. All comparisons are on day ordinals; `end` is never before `start`.
    static func weatherWindow(depart: Date, return ret: Date?, now: Date, windowDays: Int,
                              calendar: Calendar = .current) -> WeatherWindow {
        let today = calendar.startOfDay(for: now)
        let windowEnd = ItineraryDisplay.shifted(today, byDays: windowDays, calendar: calendar)
        let departDay = calendar.startOfDay(for: depart)
        let returnDay = calendar.startOfDay(for: ret ?? depart)

        let todayKey = ItineraryDisplay.key(of: today, calendar: calendar)
        let windowKey = ItineraryDisplay.key(of: windowEnd, calendar: calendar)
        let departKey = ItineraryDisplay.key(of: departDay, calendar: calendar)
        let returnKey = ItineraryDisplay.key(of: returnDay, calendar: calendar)

        let isPast = returnKey < todayKey
        if !isPast && departKey > windowKey {
            return WeatherWindow(start: departDay, end: departDay, isPast: false, tooFar: true)
        }
        let start = isPast ? departDay : (departKey > todayKey ? departDay : today)
        let rawEnd = isPast ? returnDay : (returnKey < windowKey ? returnDay : windowEnd)
        let startKey = ItineraryDisplay.key(of: start, calendar: calendar)
        let end = ItineraryDisplay.key(of: rawEnd, calendar: calendar) < startKey ? start : rawEnd
        return WeatherWindow(start: start, end: end, isPast: isPast, tooFar: false)
    }
}
