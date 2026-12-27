import Foundation

/// The decisions behind Horizon's App Intents (horizon#6), kept free of
/// AppIntents/Supabase so they are unit-tested with a fixed "today".
enum IntentLogic {
    /// Bound on every entity list the system asks for (suggestions, Spotlight).
    static let suggestionLimit = 50
    /// Bound on what is indexed in Spotlight, per entity type.
    static let indexLimit = 200
    /// Longest item a voice/Shortcuts capture may add.
    static let maxItemLength = 200

    // MARK: Session

    enum SessionGate: Equatable { case notReady, signedOut, unavailable, proceed }

    /// Whether an intent may load. Only no session or a dead one is "signed out";
    /// an unresolved stored session is "not ready", and offline proceeds (the
    /// load then fails as `.loadFailed`, not as signed out). A stored session the
    /// launch could not refresh (`StoredSessionWatch.storedSessionUnavailable`) is
    /// `.unavailable`: answered at once as `.loadFailed`, never as signed out.
    static func sessionGate(resolved: Bool, sessionUnavailable: Bool, signedIn: Bool, sessionDead: Bool) -> SessionGate {
        guard resolved else { return .notReady }
        if sessionUnavailable && !signedIn { return .unavailable }
        guard signedIn, !sessionDead else { return .signedOut }
        return .proceed
    }

    /// A live session whose family or trips did not load is a load failure.
    static func dataLoaded(hasFamily: Bool, tripsLoaded: Bool) -> Bool {
        hasFamily && tripsLoaded
    }

    // MARK: Next trip

    enum NextTrip: Equatable {
        case underway(Trip, daysLeft: Int)
        case upcoming(Trip, daysAway: Int)
        case none
    }

    /// The plan she is on now, else the soonest dated, unarchived one.
    /// Someday plans (no date) and past plans never count.
    static func nextTrip(in trips: [Trip], today: Date, calendar: Calendar = .current) -> NextTrip {
        let day = calendar.startOfDay(for: today)
        let dated = trips.filter { !$0.archived && $0.departDate != nil }
            .sorted { ($0.departDate!, $0.name) < ($1.departDate!, $1.name) }
        for trip in dated {
            let start = calendar.startOfDay(for: trip.departDate!)
            let end = calendar.startOfDay(for: trip.returnDate ?? trip.departDate!)
            guard end.isOnOrAfter(day) else { continue }
            if start.isOnOrBefore(day) {
                return .underway(trip, daysLeft: days(from: day, to: end, calendar))
            }
            return .upcoming(trip, daysAway: days(from: day, to: start, calendar))
        }
        return .none
    }

    static func nextTripDialog(_ next: NextTrip, calendar: Calendar = .current) -> String {
        switch next {
        case .none:
            return "Nothing is planned yet."
        case .underway(let trip, let left):
            // "Day N of M" from the plan's own dates and the days left, so no clock is read here.
            guard let start = trip.departDate, let end = trip.returnDate else { return "\(trip.name) is today." }
            let total = CountdownWording.ordinal(of: end, calendar: calendar) - CountdownWording.ordinal(of: start, calendar: calendar) + 1
            guard total > 1 else { return "\(trip.name) is today." }
            return "You're on \(trip.name), day \(total - left) of \(total)."
        case .upcoming(let trip, let away):
            let w = CountdownWording.describe(daysAway: away, daysLeft: nil)
            return w.prefix == nil ? "\(trip.name) is \(w.text.lowercased())." : "\(trip.name) is \(w.text)."
        }
    }

    // MARK: Weather window

    enum WeatherWindow: Equatable {
        /// Days to ask Open-Meteo for (inclusive, both start-of-day).
        case forecast(start: Date, end: Date)
        case noDates
        case past
        /// Starts beyond the forecast; `daysUntilAvailable` until the first day is in range.
        case tooFar(daysUntilAvailable: Int)
    }

    /// The part of a trip Open-Meteo can forecast: today onward, at most
    /// `WeatherService.forecastWindowDays` days out.
    static func weatherWindow(depart: Date?, ret: Date?, today: Date,
                              forecastDays: Int = WeatherService.forecastWindowDays,
                              calendar: Calendar = .current) -> WeatherWindow {
        guard let depart else { return .noDates }
        let day = calendar.startOfDay(for: today)
        let start = calendar.startOfDay(for: depart)
        let end = calendar.startOfDay(for: ret ?? depart)
        guard end.isOnOrAfter(day) else { return .past }
        guard let last = calendar.date(byAdding: .day, value: forecastDays - 1, to: day) else { return .noDates }
        let from = max(start, day)
        guard from.isOnOrBefore(last) else {
            return .tooFar(daysUntilAvailable: days(from: last, to: from, calendar))
        }
        return .forecast(start: from, end: min(end, last))
    }

    static func weatherDialog(place: String, days: [DailyWeather]) -> String {
        guard let first = days.first else { return "No forecast came back for \(place)." }
        let hi = days.map(\.tempMax).max() ?? first.tempMax
        let lo = days.map(\.tempMin).min() ?? first.tempMin
        let wet = days.compactMap(\.precipProbability).max()
        var text = days.count == 1
            ? "\(place): \(first.summary.lowercased()), \(Int(hi.rounded()))° / \(Int(lo.rounded()))°."
            : "\(place) over \(days.count) days: highs up to \(Int(hi.rounded()))°, lows down to \(Int(lo.rounded()))°."
        if let wet, wet >= 30 { text += " Up to \(wet)% chance of rain." }
        return text
    }

    // MARK: Capture

    enum CaptureCheck: Equatable {
        case ok(String)
        case empty
        case tooLong
    }

    /// One item, trimmed to a single line. Never split: a spoken "milk, eggs"
    /// is added as she said it, and Quick Add is the place for lists.
    static func checkCapture(_ text: String) -> CaptureCheck {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if line.isEmpty { return .empty }
        if line.count > maxItemLength { return .tooLong }
        return .ok(line)
    }

    // MARK: Duplicate guard

    /// Recent intent adds, so a Shortcut fired twice (or Siri re-running a
    /// request) does not add the same item to the same list twice. A key is
    /// reserved BEFORE the save, so a concurrent second run is refused too, and
    /// released if the save fails.
    struct RecentAdds {
        static let window: TimeInterval = 60
        struct Key: Hashable { let tripID: UUID; let list: String; let title: String }
        private var added: [Key: Date] = [:]

        static func key(tripID: UUID, list: String, title: String) -> Key {
            Key(tripID: tripID, list: list,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }

        /// True (and recorded) when this add may go ahead; false for a duplicate
        /// within `window`.
        mutating func reserve(_ key: Key, now: Date) -> Bool {
            added = added.filter { now.timeIntervalSince($0.value) < Self.window }
            if added[key] != nil { return false }
            added[key] = now
            return true
        }

        mutating func release(_ key: Key) { added[key] = nil }
    }

    // MARK: Entities

    /// Trips offered as suggestions: unarchived, upcoming soonest first, then
    /// someday plans, then past ones newest first. Bounded.
    static func suggestedTrips(_ trips: [Trip], today: Date, limit: Int = suggestionLimit,
                               calendar: Calendar = .current) -> [Trip] {
        let day = calendar.startOfDay(for: today)
        let live = trips.filter { !$0.archived }
        func end(_ t: Trip) -> Date? { (t.returnDate ?? t.departDate).map { calendar.startOfDay(for: $0) } }
        let upcoming = live.filter { end($0).map { $0.isOnOrAfter(day) } ?? false }
            .sorted { $0.departDate! < $1.departDate! }
        let someday = live.filter { $0.departDate == nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let past = live.filter { end($0).map { $0 < day } ?? false }
            .sorted { $0.departDate! > $1.departDate! }
        return Array((upcoming + someday + past).prefix(limit))
    }

    /// Trips whose name or destination contains `text`, in suggestion order.
    static func matchingTrips(_ trips: [Trip], text: String, today: Date,
                              limit: Int = suggestionLimit, calendar: Calendar = .current) -> [Trip] {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return suggestedTrips(trips, today: today, limit: limit, calendar: calendar) }
        let all = suggestedTrips(trips, today: today, limit: .max, calendar: calendar)
        return Array(all.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || ($0.destination?.localizedCaseInsensitiveContains(q) ?? false)
        }.prefix(limit))
    }

    /// "Jun 3 – 7, 2027" style range, or nil for a someday plan.
    static func dateLine(depart: Date?, ret: Date?) -> String? {
        guard let depart else { return nil }
        guard let ret, ret != depart else { return depart.formatted(date: .abbreviated, time: .omitted) }
        return (depart..<max(ret, depart.addingTimeInterval(1))).formatted(.interval.month(.abbreviated).day().year())
    }

    private static func days(from a: Date, to b: Date, _ calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: a, to: b).day ?? 0
    }
}
