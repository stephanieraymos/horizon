import Foundation

/// Meals are recognised from the title convention "Breakfast: ...", "Lunch: ...", "Dinner: ...".
/// Display only: nothing is stored beyond the title (redesign T3, BLOCKED B4).
enum MealSlot: String, CaseIterable, Identifiable {
    case breakfast, lunch, dinner

    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    /// What a new meal's title starts with ("Breakfast: ").
    var titlePrefix: String { "\(label): " }
    /// Where an UNTIMED meal sorts in a day that has no manual order (display only).
    var defaultMinutes: Int {
        switch self { case .breakfast: 480; case .lunch: 720; case .dinner: 1110 }
    }
}

struct ParsedMeal: Equatable {
    let slot: MealSlot
    /// The text after the prefix ("Black Bear Diner"); empty when only the prefix was typed.
    let dish: String
}

/// One line on a day, after the display rules: a single activity, or a booking's rows folded together.
struct ItineraryRow: Identifiable {
    /// The row every action applies to.
    let entry: ItineraryEntry
    /// Further synced rows of sibling bookings drawn as this one (empty for a normal row).
    let folded: [ItineraryEntry]
    let meal: ParsedMeal?
    /// What the row shows as its title (a meal shows its dish, siblings show "Check-in: Tent E + Tent F").
    let title: String

    var id: UUID { entry.id }
    var activity: ItineraryActivity { entry.activity }
    /// Synced from a booking's check-in / check-out.
    var isFromBooking: Bool { entry.activity.reservationID != nil }
    var allEntries: [ItineraryEntry] { [entry] + folded }
    var isDone: Bool { entry.activity.done ?? false }
}

/// One date on screen: its rows after merging and hiding, and how many typed rows were hidden.
struct ItineraryDayPlan: Identifiable {
    let date: Date
    /// Civil-day ordinal of `date` (see `ItineraryDisplay.key(of:)`).
    let key: Int
    let rows: [ItineraryRow]
    let hiddenCount: Int
    var id: Int { key }
}

/// Pure rules for the Itinerary tab: no views, no store, no writes. Day maths is on civil-day
/// ordinals and `Calendar.date(byAdding:)`, never a `Date` comparison.
enum ItineraryDisplay {
    // MARK: Day keys and day maths

    static func key(of date: Date, calendar: Calendar = .current) -> Int {
        CountdownWording.ordinal(of: date, calendar: calendar)
    }

    /// Start of the day `days` away from `date` (negative = earlier).
    static func shifted(_ date: Date, byDays days: Int, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: days, to: start) ?? start
    }

    /// Every date of a trip from `start` to `end` (a missing or earlier `end` = just `start`),
    /// capped so a mistyped year can't make thousands of rows.
    static func tripDays(start: Date?, end: Date?, calendar: Calendar = .current, limit: Int = 60) -> [Date] {
        guard let start else { return [] }
        let first = key(of: start, calendar: calendar)
        let span = end.map { max(key(of: $0, calendar: calendar) - first, 0) } ?? 0
        return (0...min(span, limit - 1)).map { shifted(start, byDays: $0, calendar: calendar) }
    }

    /// Where an activity can be moved: the trip's dates plus any date that already has a row,
    /// minus the day it is on, one per civil day, in date order.
    static func moveTargets(tripStart: Date?, tripEnd: Date?, existing: [Date], excluding current: Date,
                            calendar: Calendar = .current) -> [Date] {
        let skip = key(of: current, calendar: calendar)
        var byKey: [Int: Date] = [:]
        for d in tripDays(start: tripStart, end: tripEnd, calendar: calendar) + existing {
            let k = key(of: d, calendar: calendar)
            if k != skip, byKey[k] == nil { byKey[k] = calendar.startOfDay(for: d) }
        }
        return byKey.keys.sorted().compactMap { byKey[$0] }
    }

    /// "Day N" of a trip that starts on `tripStart`; nil before the start or for a someday trip.
    static func dayNumber(of date: Date, tripStart: Date?, calendar: Calendar = .current) -> Int? {
        guard let tripStart else { return nil }
        let n = key(of: date, calendar: calendar) - key(of: tripStart, calendar: calendar)
        return n >= 0 ? n + 1 : nil
    }

    // MARK: Meals

    static func meal(in title: String) -> ParsedMeal? {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        for slot in MealSlot.allCases {
            if let r = trimmed.range(of: "\(slot.label):", options: [.caseInsensitive, .anchored]) {
                return ParsedMeal(slot: slot, dish: String(trimmed[r.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    /// A repeated meal carries "Same as yesterday" (or "tomorrow") in its notes.
    static func isSameAsAnotherDay(_ notes: String?) -> Bool {
        guard let n = notes?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return n.hasPrefix("same as yesterday") || n.hasPrefix("same as tomorrow")
    }

    /// The notes a copy of `activity` carries onto the neighbouring day: a meal says where it came
    /// from, anything else keeps its own notes. `dayOffset` is where the copy goes (+1 tomorrow).
    static func copyNotes(of activity: ItineraryActivity, dayOffset: Int) -> String? {
        guard meal(in: activity.title) != nil else { return activity.notes }
        return dayOffset > 0 ? "Same as yesterday" : "Same as tomorrow"
    }

    /// A fresh activity for the copy: new id, no booking link, no manual order, not done, no cost
    /// (a cost would mirror a second expense into Money).
    static func copy(of activity: ItineraryActivity, dayOffset: Int, id: UUID = UUID()) -> ItineraryActivity {
        ItineraryActivity(id: id, time: activity.time, title: activity.title,
                          locationName: activity.locationName, mapsURL: activity.mapsURL,
                          notes: copyNotes(of: activity, dayOffset: dayOffset),
                          done: nil, reservationID: nil, sort: nil, costCents: nil, extra: activity.extra)
    }

    // MARK: Merging rows per date

    /// Every activity grouped by civil day (rows sharing a date merged on screen only) and ordered:
    /// the manual `sort` once any activity on the day has one, else by time, with an untimed
    /// Breakfast / Lunch / Dinner sitting at a sensible hour. Ties keep their stored order.
    static func timeline(days: [ItineraryDay], calendar: Calendar = .current) -> [ItineraryDayGroup] {
        var byKey: [Int: (date: Date, entries: [ItineraryEntry])] = [:]
        for day in days {
            let start = calendar.startOfDay(for: day.dayDate)
            let k = key(of: start, calendar: calendar)
            for act in day.activities {
                byKey[k, default: (start, [])].entries.append(ItineraryEntry(activity: act, dayID: day.id))
            }
        }
        return byKey.keys.sorted().compactMap { (k: Int) -> ItineraryDayGroup? in
            guard let bucket = byKey[k] else { return nil }
            let manual = bucket.entries.contains { $0.activity.sort != nil }
            let sorted = Array(bucket.entries.enumerated()).sorted { a, b in
                let ka = manual ? (a.element.activity.sort ?? .max) : orderMinutes(a.element.activity)
                let kb = manual ? (b.element.activity.sort ?? .max) : orderMinutes(b.element.activity)
                return ka != kb ? ka < kb : a.offset < b.offset
            }
            return ItineraryDayGroup(date: bucket.date, entries: sorted.map(\.element))
        }
    }

    private static func orderMinutes(_ a: ItineraryActivity) -> Int {
        if ItineraryTime.parse(a.time) != nil { return ItineraryTime.sortValue(a.time) }
        return meal(in: a.title)?.slot.defaultMinutes ?? -1
    }

    // MARK: Bookings on the day

    /// Lower-case letters and digits only: "Check-in", "check in:" and "CHECKIN" are one label.
    static func normalised(_ s: String) -> String {
        String(s.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// The label before the first colon ("Check-in" of "Check-in: Lakeside Inn").
    static func label(of title: String) -> String {
        title.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? title
    }

    /// The text after the first colon, or nil.
    static func remainder(of title: String) -> String? {
        let parts = title.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let r = String(parts[1]).trimmingCharacters(in: .whitespaces)
        return r.isEmpty ? nil : r
    }

    private static let checkLabels: Set<String> = ["checkin", "checkout"]

    /// A hand-typed row is a duplicate of a synced booking row only when ALL hold: it carries no
    /// booking link, the synced row's label is Check-in / Check-out, the times are equal (both
    /// present), and the typed title is exactly that label or exactly the synced row's whole title.
    /// "Check-in: Hilton" beside a synced "Check-in: Lakeside Inn" is a different row and stays.
    static func isHiddenDuplicate(_ typed: ItineraryActivity, of synced: ItineraryActivity) -> Bool {
        guard typed.reservationID == nil, synced.reservationID != nil,
              let timeA = ItineraryTime.display(typed.time), let timeB = ItineraryTime.display(synced.time),
              timeA == timeB else { return false }
        let syncedLabel = normalised(label(of: synced.title))
        guard checkLabels.contains(syncedLabel) else { return false }
        let typedTitle = normalised(typed.title)
        return typedTitle == syncedLabel || typedTitle == normalised(synced.title)
    }

    /// One day's rows: typed duplicates of a booking's check-in / check-out hidden, sibling
    /// bookings' synced rows folded into one, meals recognised. Nothing here writes.
    static func rows(for entries: [ItineraryEntry], reservations: [Reservation]) -> (rows: [ItineraryRow], hidden: Int) {
        let synced = entries.filter { $0.activity.reservationID != nil }
        let byID = Dictionary(reservations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var hidden = 0
        var out: [ItineraryRow] = []
        // Synced rows already placed, with their row index, to fold a sibling into.
        var placed: [(entry: ItineraryEntry, rowIndex: Int)] = []

        for entry in entries {
            let act = entry.activity
            if act.reservationID == nil {
                if synced.contains(where: { isHiddenDuplicate(act, of: $0.activity) }) { hidden += 1; continue }
                let parsed = meal(in: act.title)
                out.append(ItineraryRow(entry: entry, folded: [], meal: parsed,
                                        title: parsed.map { $0.dish.isEmpty ? $0.slot.label : $0.dish } ?? act.title))
                continue
            }
            if let hit = placed.first(where: { isSiblingRow($0.entry.activity, act, byID) }) {
                let old = out[hit.rowIndex]
                let folded = old.folded + [entry]
                out[hit.rowIndex] = ItineraryRow(entry: old.entry, folded: folded, meal: nil,
                                                 title: foldedTitle(old.entry.activity, folded.map(\.activity)))
            } else {
                placed.append((entry, out.count))
                out.append(ItineraryRow(entry: entry, folded: [], meal: nil, title: act.title))
            }
        }
        return (out, hidden)
    }

    /// Two synced rows are one line when both are check-ins (or both check-outs) at the same time of
    /// bookings that `BookingGrouping` calls siblings.
    private static func isSiblingRow(_ a: ItineraryActivity, _ b: ItineraryActivity,
                                     _ reservations: [UUID: Reservation]) -> Bool {
        guard let idA = a.reservationID, let idB = b.reservationID, idA != idB,
              let ra = reservations[idA], let rb = reservations[idB],
              normalised(label(of: a.title)) == normalised(label(of: b.title)),
              ItineraryTime.display(a.time) == ItineraryTime.display(b.time) else { return false }
        return BookingGrouping.areSiblings(ra, rb)
    }

    /// "Check-in: Tent E + Tent F", "Check-in: Harbor View (2)" for one shared name, or "Check-in (3)" with no text after the label.
    private static func foldedTitle(_ first: ItineraryActivity, _ rest: [ItineraryActivity]) -> String {
        let all = [first] + rest
        let names = all.compactMap { remainder(of: $0.title) }
        let lead = label(of: first.title)
        guard names.count == all.count else { return "\(lead) (\(all.count))" }
        var unique: [String] = []
        for n in names where !unique.contains(n) { unique.append(n) }
        return unique.count == 1 ? "\(lead): \(unique[0]) (\(all.count))" : "\(lead): \(unique.joined(separator: " + "))"
    }

    // MARK: The day list

    /// Days to draw: every date with activities, plus the trip's own empty dates when the trip is
    /// short enough (a day to add to). Sorted by date.
    static func plans(groups: [ItineraryDayGroup], reservations: [Reservation],
                      tripStart: Date?, tripEnd: Date?, calendar: Calendar = .current,
                      emptyDayLimit: Int = 31) -> [ItineraryDayPlan] {
        var out: [ItineraryDayPlan] = groups.map { g in
            let r = rows(for: g.entries, reservations: reservations)
            return ItineraryDayPlan(date: g.date, key: key(of: g.date, calendar: calendar), rows: r.rows, hiddenCount: r.hidden)
        }
        if !groups.isEmpty {
            let days = tripDays(start: tripStart, end: tripEnd, calendar: calendar, limit: emptyDayLimit + 1)
            if days.count <= emptyDayLimit {
                let have = Set(out.map(\.key))
                for d in days {
                    let k = key(of: d, calendar: calendar)
                    if !have.contains(k) { out.append(ItineraryDayPlan(date: d, key: k, rows: [], hiddenCount: 0)) }
                }
            }
        }
        return out.sorted { $0.key < $1.key }
    }
}
