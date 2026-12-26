import Foundation
import SwiftUI

/// The one countdown wording for Horizon: Home hero, Countdowns, Plans chips, the
/// trip header, the widget and Siri all read it (redesign F2). Pure integer maths on
/// civil-day ordinals, never a `Date` comparison. Compiled into the widget target
/// too, so it must import only SwiftUI / Foundation.
///
///   0 "Today" · 1 "Tomorrow" · 2-99 "in N days" · 100+ "in M months" (M = round(N/30))
///   under way, multi-day "Day N of M" · -1 "Yesterday" · below that "N days ago" · undated "No dates yet"
enum CountdownWording {
    struct Result: Equatable {
        /// The whole phrase ("in 69 days", "Day 2 of 3", "Today").
        let text: String
        /// The same phrase split for a big-number layout: "in" / "69" / "days".
        /// Words with no number ("Today", "Yesterday") put the word in `number`;
        /// "Day 2 of 3" is number "Day 2", unit "of 3".
        let prefix: String?
        let number: String
        let unit: String?
        /// True while a multi-day plan is under way ("Day N of M").
        let isUnderWay: Bool

        fileprivate init(text: String, prefix: String? = nil, number: String,
                         unit: String? = nil, isUnderWay: Bool = false) {
            self.text = text; self.prefix = prefix; self.number = number
            self.unit = unit; self.isUnderWay = isUnderWay
        }
    }

    static let undated = Result(text: "No dates yet", number: "No dates yet")

    /// Days from `today` to `start`, with an optional `end` (all civil-day ordinals,
    /// see `ordinal(of:calendar:)`). `end` before `start` is treated as no end.
    static func describe(today: Int, start: Int?, end: Int? = nil) -> Result {
        guard let start else { return undated }
        let last = max(end ?? start, start)
        let away = start - today
        if last > start, away <= 0, last - today >= 0 {
            let day = today - start + 1, total = last - start + 1
            return Result(text: "Day \(day) of \(total)", number: "Day \(day)",
                          unit: "of \(total)", isUnderWay: true)
        }
        switch away {
        case 0: return Result(text: "Today", number: "Today")
        case 1: return Result(text: "Tomorrow", number: "Tomorrow")
        case 2...99:
            return Result(text: "in \(away) days", prefix: "in", number: "\(away)", unit: "days")
        case 100...:
            let months = Int((Double(away) / 30).rounded())
            return Result(text: "in \(months) months", prefix: "in", number: "\(months)", unit: "months")
        default:
            // Over: count from the day it ended (a one-day plan ended on its start).
            let ago = today - last
            if ago <= 0 { return Result(text: "Today", number: "Today") }
            if ago == 1 { return Result(text: "Yesterday", number: "Yesterday") }
            return Result(text: "\(ago) days ago", number: "\(ago)", unit: "days ago")
        }
    }

    /// Same, from distances relative to today (the shape `Countdown` and the widget
    /// already hold): `daysAway` to the start, `daysLeft` to the end (nil = one day).
    static func describe(daysAway: Int, daysLeft: Int?) -> Result {
        describe(today: 0, start: daysAway, end: daysLeft)
    }

    /// Civil-day ordinal of `date` in `calendar` (the day's position in its era).
    ///
    /// Not `calendar.ordinality(of: .day, in: .era, ...)`: measured, that rolls over at
    /// UTC midnight whatever `calendar.timeZone` is (Los Angeles in summer flips to the
    /// next day at 17:00 local, Tokyo at 09:00), so an evening booking landed on tomorrow.
    /// Instead take the calendar's own local midnight, shift it by that zone's offset so
    /// it reads as UTC midnight of the same civil date, and count days in a UTC calendar.
    static func ordinal(of date: Date, calendar: Calendar = .current) -> Int {
        let start = calendar.startOfDay(for: date)
        let offset = calendar.timeZone.secondsFromGMT(for: start)
        let utcMidnight = start.addingTimeInterval(TimeInterval(offset))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        return utc.ordinality(of: .day, in: .era, for: utcMidnight) ?? 0
    }
}
