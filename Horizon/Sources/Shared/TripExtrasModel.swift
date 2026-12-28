import Foundation

/// Pure rules for the Overview extras (wrap up, today, tool tiles), Home's packing line and the
/// itinerary weather chip. Day maths is on civil-day ordinals, never a `Date` comparison.
/// A count that has not loaded is nil, and nil is never shown as zero.

/// Where a plan stands today.
enum TripPhase: Equatable {
    case undated, upcoming, underWay, finished

    static func of(depart: Date?, return ret: Date?, today: Date, calendar: Calendar = .current) -> TripPhase {
        guard let depart else { return .undated }
        let now = ItineraryDisplay.key(of: today, calendar: calendar)
        let start = ItineraryDisplay.key(of: depart, calendar: calendar)
        let rawEnd = ItineraryDisplay.key(of: ret ?? depart, calendar: calendar)
        let end = rawEnd < start ? start : rawEnd
        if now < start { return .upcoming }
        return now > end ? .finished : .underWay
    }

    /// The itinerary rows drawn on `date`, or none.
    static func rows(on date: Date, in plans: [ItineraryDayPlan], calendar: Calendar = .current) -> [ItineraryRow] {
        let key = ItineraryDisplay.key(of: date, calendar: calendar)
        return plans.first { $0.key == key }?.rows ?? []
    }
}

struct PackingCount: Equatable {
    var packed: Int
    var total: Int

    static func of(_ items: [PackingItem]) -> PackingCount {
        PackingCount(packed: items.filter(\.checked).count, total: items.count)
    }

    /// Home's hero line; nothing when there is nothing to pack.
    var heroText: String? { total > 0 ? "\(packed) of \(total) packed" : nil }
}

// MARK: - Wrap up

struct WrapUpRow: Identifiable, Equatable {
    enum Kind: String { case todos, packing, spend }
    let kind: Kind
    let title: String
    var id: String { kind.rawValue }
    var tab: TripPageTab { kind == .spend ? .money : .pack }
}

enum WrapUp {
    /// One row per thing known about a finished plan. nil input = not loaded = no row.
    static func rows(todos: (open: Int, total: Int)?, packing: (unpacked: Int, total: Int)?,
                     spent: Double?) -> [WrapUpRow] {
        var out: [WrapUpRow] = []
        if let todos, todos.total > 0 {
            out.append(WrapUpRow(kind: .todos, title: todos.open == 0
                ? "All to-dos done"
                : "\(todos.open) \(todos.open == 1 ? "to-do is" : "to-dos are") still open"))
        }
        if let packing, packing.total > 0 {
            out.append(WrapUpRow(kind: .packing, title: packing.unpacked == 0
                ? "Everything was packed"
                : "\(packing.unpacked) \(packing.unpacked == 1 ? "item was" : "items were") never packed"))
        }
        if let spent, spent > 0, let money = TripFormat.money(spent) {
            out.append(WrapUpRow(kind: .spend, title: "Spent \(money)"))
        }
        return out
    }
}

// MARK: - Tool tiles

enum TripTool: String, CaseIterable, Identifiable {
    case bookings, packing, todos, money, notes, photos, weather, people
    var id: String { rawValue }

    var title: String {
        switch self {
        case .bookings: "Bookings"
        case .packing:  "Packing"
        case .todos:    "To-dos"
        case .money:    "Money"
        case .notes:    "Notes"
        case .photos:   "Photos"
        case .weather:  "Weather"
        case .people:   "People"
        }
    }

    var kind: DataKind {
        switch self {
        case .bookings: .booking
        case .packing:  .packing
        case .todos:    .todo
        case .money:    .money
        case .notes:    .note
        case .photos:   .photo
        case .weather:  .weather
        case .people:   .people
        }
    }
}

/// What is known about each tool; nil = not loaded.
struct TripToolInput {
    enum Weather: Equatable {
        /// No destination or no dates, so there is no forecast to have.
        case missing
        /// Further off than a forecast reaches.
        case notYet
        case forecast, past, unknown
    }

    var isTravel: Bool
    var bookings: Int?
    var packing: PackingCount?
    var todos: (open: Int, total: Int)?
    var money: (spent: Double, expenses: Int)?
    var hasNotes: Bool?
    var photos: Int?
    var weather: Weather = .unknown
    var people: Int?
}

struct TripToolTile: Identifiable, Equatable {
    let tool: TripTool
    /// The line under the title; nil when the count is not known.
    let value: String?
    /// Known to have nothing (the value reads "Add"). False when unknown.
    let isEmpty: Bool
    var id: String { tool.rawValue }

    static func build(_ input: TripToolInput) -> [TripToolTile] {
        TripTool.allCases.compactMap { tool -> TripToolTile? in
            if tool == .packing && !input.isTravel { return nil }
            func count(_ n: Int?, _ text: (Int) -> String) -> TripToolTile {
                guard let n else { return TripToolTile(tool: tool, value: nil, isEmpty: false) }
                return TripToolTile(tool: tool, value: n == 0 ? "Add" : text(n), isEmpty: n == 0)
            }
            switch tool {
            case .bookings: return count(input.bookings) { "\($0) booked" }
            case .packing:  return count(input.packing?.total) { _ in input.packing?.heroText ?? "" }
            case .todos:
                let open = input.todos?.open ?? 0
                return count(input.todos?.total) { _ in open == 0 ? "All done" : "\(open) left" }
            case .money:
                guard let money = input.money else { return count(nil) { _ in "" } }
                if money.spent > 0 { return count(1) { _ in "\(TripFormat.money(money.spent) ?? "") spent" } }
                return count(money.expenses) { "\($0) to buy" }
            case .notes:   return count(input.hasNotes.map { $0 ? 1 : 0 }) { _ in "1 note" }
            case .photos:  return count(input.photos) { "\($0) \($0 == 1 ? "photo" : "photos")" }
            case .weather:
                switch input.weather {
                case .missing:  return TripToolTile(tool: tool, value: "Add", isEmpty: true)
                case .notYet:   return TripToolTile(tool: tool, value: "Not yet", isEmpty: false)
                case .forecast: return TripToolTile(tool: tool, value: "Forecast", isEmpty: false)
                case .past:     return TripToolTile(tool: tool, value: "What it was like", isEmpty: false)
                case .unknown:  return TripToolTile(tool: tool, value: nil, isEmpty: false)
                }
            case .people:  return count(input.people) { "\($0) going" }
            }
        }
    }
}

// MARK: - Day weather

/// Where a plan's forecast is for, and the key its cached copy is filed under.
struct WeatherTarget: Equatable {
    var name: String
    var latitude: Double?
    var longitude: Double?
    /// Geocoded when there are no coordinates.
    var query: String

    /// The linked place when there is one, else the destination text; nil with neither.
    static func of(place: Place?, destinationName: String?) -> WeatherTarget? {
        if let place {
            return WeatherTarget(name: place.name, latitude: place.latitude, longitude: place.longitude,
                                 query: place.address?.nilIfBlank ?? place.name)
        }
        guard let d = destinationName?.nilIfBlank else { return nil }
        return WeatherTarget(name: d, query: d)
    }

    func cacheKey(start: Date, end: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        let loc = latitude.map { "\($0),\(longitude ?? 0)" } ?? query.lowercased()
        return "\(loc)|\(f.string(from: start))|\(f.string(from: end))"
    }
}

enum DayWeather {
    /// A forecast for today or later is trusted this long.
    static let maxForecastAge: TimeInterval = 24 * 3600

    /// The weather for one day from the trip's cached forecast (no request). nil when the cache
    /// does not cover the day, only holds a forecast too old to show, or was fetched for another
    /// destination or other dates.
    static func day(for date: Date, cache: WeatherCache?, target: WeatherTarget?, depart: Date?, return ret: Date?,
                    now: Date, calendar: Calendar = .current) -> DailyWeather? {
        guard let cache, let target, let depart else { return nil }
        // The window as of the fetch, so a new day alone does not blank a forecast still in date.
        let window = OverviewModel.weatherWindow(depart: depart, return: ret, now: cache.fetchedAt,
                                                 windowDays: WeatherService.forecastWindowDays, calendar: calendar)
        guard cache.key == target.cacheKey(start: window.start, end: window.end, calendar: calendar) else { return nil }
        let key = ItineraryDisplay.key(of: date, calendar: calendar)
        guard let found = cache.daily.first(where: { ItineraryDisplay.key(of: $0.date, calendar: calendar) == key })
        else { return nil }
        // Fetched after the day: that is what the weather was.
        if key < ItineraryDisplay.key(of: cache.fetchedAt, calendar: calendar) { return found }
        // A day that has since passed only has its old forecast: not shown as fact.
        if key < ItineraryDisplay.key(of: now, calendar: calendar) { return nil }
        return now.timeIntervalSince(cache.fetchedAt) < maxForecastAge ? found : nil
    }
}
