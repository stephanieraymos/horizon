import Foundation

enum TripFormat {
    /// "Mar 4 – 8, 2026", "Aug 4 – Sep 2, 2023", or "Mar 4, 2026" for a single day.
    /// Each date is unbreakable, so a wrap only falls after the dash. `repeatMonth` writes a
    /// same-month range as two whole dates ("Jan 7 – Jan 14, 2027"), for text large enough to wrap.
    static func dateRange(_ depart: Date?, _ ret: Date?, repeatMonth: Bool = false) -> String {
        guard let depart else { return "No dates yet" }
        let cal = Calendar.current
        guard let ret, cal.startOfDay(for: ret) != cal.startOfDay(for: depart) else {
            return unbroken(depart.formatted(.dateTime.month(.abbreviated).day().year()))
        }
        let sameYear = cal.component(.year, from: depart) == cal.component(.year, from: ret)
        let sameMonth = sameYear && cal.component(.month, from: depart) == cal.component(.month, from: ret)
        if sameMonth, !repeatMonth {
            // e.g. "Oct 1 – 4, 2026". Note: formatting a Date with only .day().year()
            // (no month) renders as a garbled "2026 (day: 4)", so build the end from
            // components instead.
            let start = depart.formatted(.dateTime.month(.abbreviated).day())
            let endDay = cal.component(.day, from: ret)
            let year = cal.component(.year, from: ret)
            return joined(start, "\(endDay), \(year)")
        } else if sameYear {
            let start = depart.formatted(.dateTime.month(.abbreviated).day())
            let end = ret.formatted(.dateTime.month(.abbreviated).day().year())
            return joined(start, end)
        } else {
            let start = depart.formatted(.dateTime.month(.abbreviated).day().year())
            let end = ret.formatted(.dateTime.month(.abbreviated).day().year())
            return joined(start, end)
        }
    }

    /// Non-breaking spaces (U+00A0), so one date or phrase never splits across lines.
    static func unbroken(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    /// Two dates as a range; the only break is after the dash.
    static func joined(_ start: String, _ end: String) -> String {
        "\(unbroken(start))\u{00A0}– \(unbroken(end))"
    }

    /// With cents ("$52.40"): for a bank amount, where whole dollars would hide the match.
    static func exactMoney(_ amount: Double) -> String {
        amount.formatted(.currency(code: "USD"))
    }

    static func money(_ amount: Double?) -> String? {
        guard let amount else { return nil }
        return amount.formatted(.currency(code: "USD").precision(.fractionLength(0)))
    }
}
