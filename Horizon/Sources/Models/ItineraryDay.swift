import Foundation

/// One scheduled activity within a day. JSON keys match TheGlade exactly
/// (`location_name`, `maps_url`) so the shared `fam_trip_itinerary.activities`
/// jsonb stays decodable by both apps. `done` is additive — Glade ignores it.
struct ItineraryActivity: Codable, Hashable, Identifiable {
    var id: UUID = UUID()
    var time: String?          // "HH:MM" or nil for all-day
    var title: String
    var locationName: String?
    var mapsURL: String?
    var notes: String?
    var done: Bool?
    /// Set when this activity was auto-generated from a reservation's check-in /
    /// check-out, so it can be updated/removed in sync when the reservation
    /// changes. Additive JSON key — other apps sharing the table ignore it.
    var reservationID: UUID?
    /// Manual display order within its day. nil = "auto" (order by time); set once
    /// the user drags to reorder. Additive JSON key.
    var sort: Int?
    /// Optional cost for this activity (cents). When set, it's mirrored into the
    /// Money ledger as an expense. Additive JSON key.
    var costCents: Int?
    /// Keys this app does not model (The Glade shares the column), kept and written back.
    var extra: [String: JSONValue] = [:]

    var costDollars: Double? { costCents.map { Double($0) / 100 } }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, time, title
        case locationName = "location_name"
        case mapsURL = "maps_url"
        case notes, done
        case reservationID = "reservation_id"
        case sort
        case costCents = "cost_cents"
    }
}

/// Lossless coding (the `ContentBlock.extra` pattern). In an extension so the memberwise init stays.
extension ItineraryActivity {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        time = try c.decodeIfPresent(String.self, forKey: .time)
        title = try c.decode(String.self, forKey: .title)
        locationName = try c.decodeIfPresent(String.self, forKey: .locationName)
        mapsURL = try c.decodeIfPresent(String.self, forKey: .mapsURL)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        done = try c.decodeIfPresent(Bool.self, forKey: .done)
        reservationID = try c.decodeIfPresent(UUID.self, forKey: .reservationID)
        sort = try c.decodeIfPresent(Int.self, forKey: .sort)
        costCents = try c.decodeIfPresent(Int.self, forKey: .costCents)
        let all = try decoder.container(keyedBy: AnyCodingKey.self)
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        var unknown: [String: JSONValue] = [:]
        for key in all.allKeys where !known.contains(key.stringValue) {
            unknown[key.stringValue] = try all.decode(JSONValue.self, forKey: key)
        }
        extra = unknown
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(time, forKey: .time)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(locationName, forKey: .locationName)
        try c.encodeIfPresent(mapsURL, forKey: .mapsURL)
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encodeIfPresent(done, forKey: .done)
        try c.encodeIfPresent(reservationID, forKey: .reservationID)
        try c.encodeIfPresent(sort, forKey: .sort)
        try c.encodeIfPresent(costCents, forKey: .costCents)
        var all = encoder.container(keyedBy: AnyCodingKey.self)
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        for (key, value) in extra where !known.contains(key) {
            try all.encode(value, forKey: AnyCodingKey(key))
        }
    }
}

/// Time parsing/formatting for itinerary activities. Stored `time` may be any
/// legacy format ("2:00pm", "14:00") or the current "h:mm a"; these normalize it.
enum ItineraryTime {
    private static func formatter(_ fmt: String) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = fmt; return f
    }
    static func parse(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        for fmt in ["h:mm a", "h:mma", "HH:mm", "H:mm"] {
            if let d = formatter(fmt).date(from: s) { return d }
        }
        return nil
    }
    static func format(_ date: Date) -> String { formatter("h:mm a").string(from: date) }
    /// Consistent "h:mm a" for display; nil for all-day / blank / unparseable.
    static func display(_ s: String?) -> String? { parse(s).map(format) }
    /// Minutes since midnight for sorting; all-day/unparseable sorts first.
    static func sortValue(_ s: String?) -> Int {
        guard let d = parse(s) else { return -1 }
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}

/// One activity flattened out of its day row, keeping a link back to the row it
/// lives in (multiple rows can share a date; the timeline merges them).
struct ItineraryEntry: Identifiable {
    let activity: ItineraryActivity
    let dayID: UUID
    var id: UUID { activity.id }
}

/// A calendar day's worth of activities for the timeline, time-sorted.
struct ItineraryDayGroup: Identifiable {
    let date: Date
    let entries: [ItineraryEntry]
    var id: Date { date }
}

/// Mirror of `fam_trip_itinerary` (one row per day; activities as a jsonb array).
struct ItineraryDay: Codable, Identifiable, Hashable {
    let id: UUID
    var tripID: UUID
    var dayDate: Date
    var activities: [ItineraryActivity]

    enum CodingKeys: String, CodingKey {
        case id
        case tripID = "trip_id"
        case dayDate = "day_date"
        case activities
    }

    init(id: UUID = UUID(), tripID: UUID, dayDate: Date, activities: [ItineraryActivity] = []) {
        self.id = id; self.tripID = tripID; self.dayDate = dayDate; self.activities = activities
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        tripID = try c.decode(UUID.self, forKey: .tripID)
        dayDate = try decodeDateOnly(c, forKey: .dayDate)
        activities = try c.decodeIfPresent([ItineraryActivity].self, forKey: .activities) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(tripID, forKey: .tripID)
        try encodeDateOnly(&c, dayDate, forKey: .dayDate)
        try c.encode(activities, forKey: .activities)
    }
}

/// Pure edits to the stored day rows, kept out of the store so they can be tested.
enum ItineraryEdit {
    /// A booking sync replaces its own check-in / check-out rows with fresh ones; this carries the
    /// replaced rows' unknown keys onto them. Matched by label ("Check-in"), else by position when
    /// the booking's type (and so its labels) changed.
    static func carryingExtra(from old: [ItineraryActivity], to new: [ItineraryActivity]) -> [ItineraryActivity] {
        func label(_ a: ItineraryActivity) -> String { ItineraryDisplay.normalised(ItineraryDisplay.label(of: a.title)) }
        var out = new
        var used = Set<Int>()
        for i in out.indices {
            for j in old.indices where !used.contains(j) && label(old[j]) == label(out[i]) {
                out[i].extra.merge(old[j].extra) { current, _ in current }
                used.insert(j)
            }
        }
        let newLabels = Set(new.map(label))
        for i in out.indices where !old.contains(where: { label($0) == label(out[i]) }) {
            guard old.indices.contains(i), !used.contains(i), !newLabels.contains(label(old[i])) else { continue }
            out[i].extra.merge(old[i].extra) { current, _ in current }
            used.insert(i)
        }
        return out
    }

    /// `days` with one activity's `done` changed in place (position and every other key kept),
    /// and the ids of the rows that changed (`done: nil` flips it). nil when the activity is in no row or is already
    /// in that state. Duplicate rows elsewhere are not touched.
    static func settingDone(in days: [ItineraryDay], activityID: UUID, done: Bool?) -> (days: [ItineraryDay], affected: Set<UUID>)? {
        var days = days
        for i in days.indices {
            guard let j = days[i].activities.firstIndex(where: { $0.id == activityID }) else { continue }
            let target = done ?? !(days[i].activities[j].done ?? false)   // nil = flip
            if (days[i].activities[j].done ?? false) == target { return nil }
            days[i].activities[j].done = target
            return (days, [days[i].id])
        }
        return nil
    }
}
