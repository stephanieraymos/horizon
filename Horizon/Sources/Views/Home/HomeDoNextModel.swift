import Foundation

/// One row of Home's "Do next": an open to-do and the plan it belongs to.
struct HomeDoNextItem: Identifiable, Equatable {
    let todo: TripTodo
    let tripID: UUID
    let tripName: String
    /// Civil days from today to the due date: negative = overdue, nil = no due date.
    let dueInDays: Int?

    var id: UUID { todo.id }
    var isOverdue: Bool { (dueInDays ?? 0) < 0 }
}

/// "Do next" (redesign H2): the open to-dos across her upcoming plans, soonest due first, a few
/// shown. Pure: built from values on civil-day ordinals, so no `Date` is compared with `>=`/`<=`.
struct HomeDoNext: Equatable {
    /// How many rows Home shows.
    static let limit = 3
    /// How many upcoming plans' to-dos are asked for.
    static let scopeCap = 20

    let items: [HomeDoNextItem]
    /// Every open to-do in scope, before the limit.
    let totalOpen: Int

    var moreCount: Int { max(totalOpen - items.count, 0) }

    /// The plans whose to-dos matter: not archived, dated, not yet over. Soonest first, capped.
    static func scopeTripIDs(trips: [Trip], todayOrd: Int, calendar: Calendar = .current,
                             cap: Int = scopeCap) -> [UUID] {
        upcomingTrips(trips, todayOrd: todayOrd, calendar: calendar).prefix(cap).map(\.id)
    }

    static func build(todos: [TripTodo], trips: [Trip], todayOrd: Int, calendar: Calendar = .current,
                      limit: Int = limit) -> HomeDoNext {
        let scoped = upcomingTrips(trips, todayOrd: todayOrd, calendar: calendar)
        var tripByID: [UUID: Trip] = [:]
        var tripStart: [UUID: Int] = [:]
        for t in scoped {
            tripByID[t.id] = t
            tripStart[t.id] = t.departDate.map { CountdownWording.ordinal(of: $0, calendar: calendar) } ?? Int.max
        }
        var rows: [(item: HomeDoNextItem, start: Int)] = []
        for todo in todos where !todo.done {
            guard let trip = tripByID[todo.tripID] else { continue }
            let due = todo.dueDate.map { CountdownWording.ordinal(of: $0, calendar: calendar) - todayOrd }
            rows.append((HomeDoNextItem(todo: todo, tripID: trip.id, tripName: trip.name, dueInDays: due),
                         tripStart[trip.id] ?? Int.max))
        }
        rows.sort { a, b in
            switch (a.item.dueInDays, b.item.dueInDays) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: break
            }
            if a.start != b.start { return a.start < b.start }
            if a.item.todo.sort != b.item.todo.sort { return a.item.todo.sort < b.item.todo.sort }
            let byTitle = a.item.todo.title.localizedCaseInsensitiveCompare(b.item.todo.title)
            if byTitle != .orderedSame { return byTitle == .orderedAscending }
            return a.item.id.uuidString < b.item.id.uuidString
        }
        return HomeDoNext(items: rows.prefix(limit).map { $0.item }, totalOpen: rows.count)
    }

    private static func upcomingTrips(_ trips: [Trip], todayOrd: Int, calendar: Calendar) -> [Trip] {
        trips
            .compactMap { t -> (Trip, Int)? in
                guard !t.archived, let start = t.departDate else { return nil }
                let startOrd = CountdownWording.ordinal(of: start, calendar: calendar)
                let endOrd = CountdownWording.ordinal(of: t.returnDate ?? start, calendar: calendar)
                return endOrd >= todayOrd ? (t, startOrd) : nil
            }
            .sorted { $0.1 < $1.1 }
            .map { $0.0 }
    }
}

/// Today's bookings for the Trip Mode card on Home.
enum HomeTodayBookings {
    /// The plan's bookings that start today (not yet started: Home's fetch is "from now on"),
    /// in time order, at most `limit`.
    static func select(_ reservations: [Reservation], tripID: UUID, todayOrd: Int,
                       calendar: Calendar = .current, limit: Int = 4) -> [Reservation] {
        reservations
            .filter { r in
                guard r.tripID == tripID, let start = r.startAt else { return false }
                return CountdownWording.ordinal(of: start, calendar: calendar) == todayOrd
            }
            .sorted { ($0.startAt ?? .distantFuture) < ($1.startAt ?? .distantFuture) }
            .prefix(limit)
            .map { $0 }
    }
}
