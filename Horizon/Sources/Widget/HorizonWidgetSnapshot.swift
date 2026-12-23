import Foundation

/// What the app hands the Home Screen widget (horizon#3), and the widget's only
/// input. Compiled into BOTH targets: the app writes it to the shared app group
/// after every load, the widget reads it. The widget never signs in or talks to
/// Supabase; everything it shows is in here.
///
/// Days are stored as "yyyy-MM-dd" strings, not `Date`s, so the count is a plain
/// calendar-day difference on the widget's own clock: it rolls over at midnight
/// without the app running, and a time-zone change can't shift a date by one.
struct HorizonWidgetSnapshot: Codable, Equatable {
    enum State: String, Codable { case signedOut, ready }

    struct Item: Codable, Equatable {
        /// "trip-<uuid>" / "event-<uuid>" / "birthday-<uuid>" — the Countdown id.
        var id: String
        var title: String
        /// First day, "yyyy-MM-dd".
        var day: String
        /// Last day of a multi-day plan, "yyyy-MM-dd"; nil for a single day.
        var endDay: String?
        /// "Trip", "Party", "Birthday"…
        var badge: String
        var systemImage: String
        /// `horizon://trip/<uuid>` or `horizon://event/<uuid>`; nil = open the app.
        var link: String?
    }

    /// Trip Mode (horizon#22): the trip she is away on. Days are "yyyy-MM-dd" like `Item`, so "Day N
    /// of M" rolls over at midnight on the widget's own clock. Nil = not away, or not known.
    struct TripMode: Codable, Equatable {
        var tripID: String
        var title: String
        /// First and last away day, both included.
        var startDay: String
        var endDay: String
        /// `horizon://trip/<uuid>`.
        var link: String?
    }

    var state: State
    /// Upcoming items, soonest first (the app's Countdown order). Capped at
    /// `maxItems` so the shared file stays tiny.
    var items: [Item]
    var writtenAt: Date
    /// Optional, so a snapshot written before Trip Mode still decodes.
    var tripMode: TripMode?

    init(state: State, items: [Item], writtenAt: Date, tripMode: TripMode? = nil) {
        self.state = state
        self.items = items
        self.writtenAt = writtenAt
        self.tripMode = tripMode
    }

    static let maxItems = 12
    /// Older than this, the widget says "Open Horizon to refresh" under the count.
    static let staleAfter: TimeInterval = 3 * 24 * 60 * 60

    static let appGroup = "group.com.stephanieraymos.horizon"
    static let defaultsKey = "widget.snapshot.v1"
    static let widgetKind = "HorizonNextUp"

    static func signedOut(at date: Date = Date()) -> HorizonWidgetSnapshot {
        HorizonWidgetSnapshot(state: .signedOut, items: [], writtenAt: date)
    }

    // MARK: Storage (app group)

    static func read(from defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> HorizonWidgetSnapshot? {
        guard let data = defaults?.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(HorizonWidgetSnapshot.self, from: data)
    }

    /// Returns false when nothing changed (no write, no timeline reload needed).
    /// `writtenAt` is ignored in the comparison, so re-publishing the same items
    /// doesn't churn the widget's timeline.
    @discardableResult
    static func write(_ snapshot: HorizonWidgetSnapshot,
                      to defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> Bool {
        guard let defaults else { return false }
        if let old = read(from: defaults), old.state == snapshot.state, old.items == snapshot.items, old.tripMode == snapshot.tripMode,
           Date().timeIntervalSince(old.writtenAt) < staleAfter / 2 {
            return false
        }
        guard let data = try? JSONEncoder().encode(snapshot) else { return false }
        defaults.set(data, forKey: defaultsKey)
        return true
    }

    // MARK: What the widget shows at a moment

    enum Display: Equatable {
        /// Never written (app not opened since install) or signed out.
        case signedOut
        /// Signed in, nothing coming up.
        case empty(stale: Bool)
        /// `daysAway` 0 = today; `daysLeft` set while a multi-day plan is under way.
        case countdown(item: Item, daysAway: Int, daysLeft: Int?, stale: Bool)
        /// Trip Mode is on: "Day `day` of `total`".
        case tripDay(tripMode: TripMode, day: Int, total: Int, stale: Bool)
    }

    /// Picks the first item that hasn't ended by `now` and counts days on the
    /// calendar `now` is in. Pure, so the timeline (midnight entries) and the
    /// unit tests share it.
    static func display(_ snapshot: HorizonWidgetSnapshot?, at now: Date,
                        calendar: Calendar = .current) -> Display {
        guard let snapshot, snapshot.state == .ready else { return .signedOut }
        let stale = now.timeIntervalSince(snapshot.writtenAt) > staleAfter
        let today = calendar.startOfDay(for: now)
        func days(to raw: String) -> Int? {
            guard let d = day(raw, calendar: calendar) else { return nil }
            return calendar.dateComponents([.day], from: today, to: d).day
        }
        // Trip Mode wins while today is inside its window; outside it (a day on, or a stale
        // snapshot), the normal countdown shows.
        if let mode = snapshot.tripMode, let from = days(to: mode.startDay), let to = days(to: mode.endDay),
           from <= 0, to >= 0 {
            return .tripDay(tripMode: mode, day: -from + 1, total: to - from + 1, stale: stale)
        }
        for item in snapshot.items {
            guard let away = days(to: item.day) else { continue }
            let end = item.endDay.flatMap(days(to:)) ?? away
            if end < 0 { continue }               // over
            if away <= 0 && end > away {          // multi-day and under way, last day included
                return .countdown(item: item, daysAway: away, daysLeft: end, stale: stale)
            }
            return .countdown(item: item, daysAway: max(away, 0), daysLeft: nil, stale: stale)
        }
        return .empty(stale: stale)
    }

    /// The big number and its caption, shared by the widget and its tests.
    /// `daysLeft` 0 is the last day of a multi-day plan: still under way.
    static func labels(daysAway: Int, daysLeft: Int?) -> (big: String, caption: String) {
        if let daysLeft {
            switch daysLeft {
            case 0:  return ("Last day", "Under way")
            case 1:  return ("1", "day left")
            default: return ("\(daysLeft)", "days left")
            }
        }
        switch daysAway {
        case 0:  return ("Today", "It's here")
        case 1:  return ("1", "day to go")
        default: return ("\(daysAway)", "days to go")
        }
    }

    /// The big text and caption for Trip Mode, shared by the widget and its tests.
    static func tripDayLabels(day: Int, total: Int) -> (big: String, caption: String) {
        ("Day \(day)", "of \(total)")
    }

    /// Midnights after `now` at which the display can change, for the timeline.
    static func nextMidnights(after now: Date, count: Int, calendar: Calendar = .current) -> [Date] {
        var out: [Date] = []
        var cursor = calendar.startOfDay(for: now)
        for _ in 0..<count {
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            out.append(next)
            cursor = next
        }
        return out
    }

    /// "yyyy-MM-dd" in `calendar`'s time zone, built from components (never a
    /// formatter's own zone).
    static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func day(_ raw: String, calendar: Calendar = .current) -> Date? {
        let parts = raw.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
