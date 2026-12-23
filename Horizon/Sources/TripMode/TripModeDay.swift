import Foundation

/// Calendar days as "yyyy-MM-dd" keys, and the arithmetic Trip Mode needs on them (horizon#22).
///
/// Pure on purpose: no Horizon types, and NO `Date` comparison anywhere (`Date >=` / `<=` crash
/// the iOS 27.2 simulator). A day is compared as a whole-day ordinal (days since 1970-01-01 in
/// the proleptic Gregorian calendar), so a time-zone change or a DST night can never move a day
/// by one. Only `key(for:)` touches a `Date`, and only to read its calendar components.
enum TripModeDay {
    /// "yyyy-MM-dd" for the calendar day `date` falls on in `calendar`'s zone.
    static func key(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Days since 1970-01-01, or nil when `key` is not a real calendar day.
    static func ordinal(_ key: String) -> Int? {
        let parts = key.prefix(10).split(separator: "-", omittingEmptySubsequences: false)
        guard key.count >= 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), d >= 1, d <= daysInMonth(year: y, month: m) else { return nil }
        // Days from civil (Howard Hinnant's algorithm).
        let yy = m <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    /// The key `days` after `key` (negative = before); nil for an invalid key.
    static func adding(_ days: Int, to key: String) -> String? {
        guard let n = ordinal(key) else { return nil }
        return fromOrdinal(n + days)
    }

    /// Whole days from `a` to `b` (b - a); nil when either is invalid.
    static func daysBetween(_ a: String, _ b: String) -> Int? {
        guard let x = ordinal(a), let y = ordinal(b) else { return nil }
        return y - x
    }

    private static func fromOrdinal(_ z0: Int) -> String {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }
}
