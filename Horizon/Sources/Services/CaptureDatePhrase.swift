import Foundation

/// Turns the words a note used for "when" ("the night before we leave", "next
/// Friday", "June 3") into a `ParsedDue`, in code (horizon#5). The on-device
/// model only copies the phrase out of the note; it never does date arithmetic,
/// which is where small models slip. Anything not recognised resolves to nil
/// (no due date): the review screen lets her add one, which beats a wrong date.
///
/// Rules, fixed so the same words always give the same date:
/// - Trip-relative: "the night/day before we leave" = departure −1; "N days
///   before we leave/the trip" = departure −N; "the day we leave/morning of"
///   = departure 0; "before we leave" with no count = departure −1; "when/the
///   day we get back" = return 0; "the day after we get back" = return +1;
///   "N days after we get back" = return +N. "After the trip" counts from the
///   return ("N days after the trip" = return +N, "the day after the trip" =
///   return +1), and a bare "after the trip" is left unresolved. "The week
///   before" = 7 days.
/// - Calendar-relative (resolved against `today`, written as an explicit date):
///   today/tonight, tomorrow, the day after tomorrow, "in N days/weeks".
/// - Weekdays: "friday", "on friday", "this friday" = the next Friday after
///   today (today itself excluded); "next friday" = the Friday of NEXT week.
/// - Explicit dates: "2027-06-03", "6/3", "June 3", "3 June", "June 3rd" — the
///   next such date on or after today when no year is given.
enum CaptureDatePhrase {
    static func resolve(_ phrase: String?, today: Date = Date(),
                        calendar: Calendar = .current) -> ParsedDue? {
        guard let raw = phrase?.lowercased(), !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let words = raw
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'/-")).inverted)
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        let text = " " + words.joined(separator: " ") + " "
        let start = calendar.startOfDay(for: today)

        func explicit(_ d: Date) -> ParsedDue {
            ParsedDue(anchor: "none", offsetDays: 0, date: dateString(d, calendar: calendar))
        }
        func has(_ s: String) -> Bool { text.contains(" \(s) ") }
        func hasAny(_ list: [String]) -> Bool { list.contains { has($0) } }

        // 1. A literal date wins over everything else.
        if let d = literalDate(words, today: start, calendar: calendar) { return explicit(d) }

        // 2. Trip-relative.
        // "trip" alone names the trip, not the leaving: "after the trip" is
        // after she gets back, never after departure.
        let leaves = hasAny(departurePhrases)
        let tripOnly = !leaves && hasAny(tripPhrases)
        let departs = leaves || tripOnly
        let returns = hasAny(returnPhrases)
        let count = leadingCount(words)
        if tripOnly && has("after") && !has("before") {
            if let n = count { return ParsedDue(anchor: "return", offsetDays: n, date: nil) }
            if has("day after") || has("morning after") { return ParsedDue(anchor: "return", offsetDays: 1, date: nil) }
            return nil   // "after the trip": no particular day; she can pick one in review
        }
        if returns && !leaves {
            if let n = count, hasAny(["after", "later"]) { return ParsedDue(anchor: "return", offsetDays: n, date: nil) }
            if has("day after") || has("morning after") { return ParsedDue(anchor: "return", offsetDays: 1, date: nil) }
            if let n = count, has("before") { return ParsedDue(anchor: "return", offsetDays: -n, date: nil) }
            if has("night before") || has("day before") { return ParsedDue(anchor: "return", offsetDays: -1, date: nil) }
            return ParsedDue(anchor: "return", offsetDays: 0, date: nil)
        }
        if departs || has("night before") || has("day before") || has("morning of") || has("day of") {
            if let n = count, has("before") { return ParsedDue(anchor: "departure", offsetDays: -n, date: nil) }
            if let n = count, has("after") { return ParsedDue(anchor: "departure", offsetDays: n, date: nil) }
            if has("night before") || has("day before") || has("evening before") { return ParsedDue(anchor: "departure", offsetDays: -1, date: nil) }
            if has("day after") { return ParsedDue(anchor: "departure", offsetDays: 1, date: nil) }
            if has("before") && !hasAny(["morning of", "day of", "day we", "when we"]) {
                return ParsedDue(anchor: "departure", offsetDays: -1, date: nil)
            }
            return ParsedDue(anchor: "departure", offsetDays: 0, date: nil)
        }

        // 3. Calendar-relative.
        if has("day after tomorrow") { return calendar.date(byAdding: .day, value: 2, to: start).map(explicit) }
        if has("tomorrow") { return calendar.date(byAdding: .day, value: 1, to: start).map(explicit) }
        if has("today") || has("tonight") || has("this morning") || has("this evening") { return explicit(start) }
        // `count` is already in days ("two weeks" → 14).
        if has("in"), let n = count, hasAny(["day", "days", "week", "weeks"]) {
            return calendar.date(byAdding: .day, value: n, to: start).map(explicit)
        }
        if has("next week") { return calendar.date(byAdding: .day, value: 7, to: start).map(explicit) }

        // 4. Weekdays.
        if let (index, word) = words.enumerated().lazy.compactMap({ i, w in weekdays[w].map { (i, $0) } }).first {
            let upcoming = nextWeekday(word, after: start, calendar: calendar)
            let isNext = index > 0 && words[index - 1] == "next"
            guard isNext else { return explicit(upcoming) }
            // "next Friday" = the Friday of next week: push a Friday that is still
            // in this week out by seven days.
            // Compare week starts, not `.weekOfYear` (which ignores the year and
            // splits the week that spans Dec 31 / Jan 1).
            let thisWeek = calendar.dateInterval(of: .weekOfYear, for: upcoming)?.start
                == calendar.dateInterval(of: .weekOfYear, for: start)?.start
            return (thisWeek ? calendar.date(byAdding: .day, value: 7, to: upcoming) : upcoming).map(explicit)
        }
        return nil
    }

    // MARK: Vocabulary

    private static let departurePhrases = [
        "we leave", "i leave", "leave", "leaving", "we go", "we head out", "head out", "departure", "depart",
        "we fly", "flight out", "we drive up", "we set off",
    ]
    private static let tripPhrases = ["the trip", "trip"]
    private static let returnPhrases = [
        "get back", "we're back", "back home", "come back", "coming back", "we return", "return", "get home",
        "come home", "coming home", "home",
    ]
    private static let weekdays: [String: Int] = [
        "sunday": 1, "sun": 1, "monday": 2, "mon": 2, "tuesday": 3, "tue": 3, "tues": 3,
        "wednesday": 4, "wed": 4, "thursday": 5, "thu": 5, "thurs": 5, "friday": 6, "fri": 6,
        "saturday": 7, "sat": 7,
    ]
    private static let numberWords: [String: Int] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "couple": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "fourteen": 14,
    ]
    private static let months: [String: Int] = [
        "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4,
        "may": 5, "june": 6, "jun": 6, "july": 7, "jul": 7, "august": 8, "aug": 8,
        "september": 9, "sep": 9, "sept": 9, "october": 10, "oct": 10, "november": 11, "nov": 11,
        "december": 12, "dec": 12,
    ]

    /// The number in front of a day/night/week unit: "two days before" → 2,
    /// "a week before" → 7, "3 nights before" → 3.
    private static func leadingCount(_ words: [String]) -> Int? {
        for (i, w) in words.enumerated() where i > 0 {
            let unit: Int
            switch w {
            case "day", "days", "night", "nights": unit = 1
            case "week", "weeks": unit = 7
            default: continue
            }
            var prev = words[i - 1]
            if prev == "of", i >= 2 { prev = words[i - 2] }   // "a couple of days"
            if let n = Int(prev) ?? numberWords[prev] { return n * unit }
            if prev == "the", unit == 7 { return 7 }          // "the week before" = one week
        }
        return nil
    }

    private static func nextWeekday(_ weekday: Int, after start: Date, calendar: Calendar) -> Date {
        let today = calendar.component(.weekday, from: start)
        var delta = (weekday - today + 7) % 7
        if delta == 0 { delta = 7 }
        return calendar.date(byAdding: .day, value: delta, to: start) ?? start
    }

    private static func literalDate(_ words: [String], today: Date, calendar: Calendar) -> Date? {
        func make(_ y: Int?, _ m: Int, _ d: Int) -> Date? {
            guard (1...12).contains(m), (1...31).contains(d) else { return nil }
            if let y {
                let date = calendar.date(from: DateComponents(year: y, month: m, day: d))
                // Reject rollovers like Feb 30 → Mar 2.
                return date.flatMap { calendar.component(.day, from: $0) == d ? $0 : nil }
            }
            let year = calendar.component(.year, from: today)
            for y in [year, year + 1] {
                if let date = make(y, m, d), date.isOnOrAfter(today) { return date }
            }
            return nil
        }
        func dayNumber(_ w: String) -> Int? {
            Int(w.replacingOccurrences(of: "st", with: "").replacingOccurrences(of: "nd", with: "")
                .replacingOccurrences(of: "rd", with: "").replacingOccurrences(of: "th", with: ""))
        }
        for (i, w) in words.enumerated() {
            let iso = w.split(separator: "-").compactMap { Int($0) }
            if iso.count == 3, iso[0] > 1900 { return make(iso[0], iso[1], iso[2]) }
            let slash = w.split(separator: "/").compactMap { Int($0) }
            if slash.count == 2 { return make(nil, slash[0], slash[1]) }
            if slash.count == 3 { return make(slash[2] < 100 ? 2000 + slash[2] : slash[2], slash[0], slash[1]) }
            if let m = months[w] {
                // "may" is also a verb: only a month when a day number is beside it.
                if i + 1 < words.count, let d = dayNumber(words[i + 1]) { return make(nil, m, d) }
                if i > 0, let d = dayNumber(words[i - 1]) { return make(nil, m, d) }
                if i + 2 < words.count, words[i + 1] == "the", let d = dayNumber(words[i + 2]) { return make(nil, m, d) }
            }
        }
        return nil
    }

    /// "yyyy-MM-dd" from components, so the zone never shifts the day.
    static func dateString(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
