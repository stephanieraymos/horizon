import Foundation

/// Where Trip Mode says a person is (horizon#22). `unknown` is what a failed or unfinished load
/// answers: it is never reported as `home`, because "home" switches other apps back on.
enum TripModeState: Equatable {
    case unknown
    case home
    case away(TripModeAway)

    var away: TripModeAway? {
        if case .away(let a) = self { return a }
        return nil
    }
}

/// "Day N of M" for the trip that is on today.
struct TripModeAway: Equatable {
    let dayNumber: Int
    let totalDays: Int
    let window: TripModeWindow
    var tripID: String { window.tripID }
}

/// One trip as the rule sees it. `isTraveller` is decided by the caller (name in `travelers`, or a
/// non-declined attendee row, and no declined row): the rule has no people or Horizon types.
struct TripModeCandidate: Equatable {
    let id: String
    /// Planned first day, "yyyy-MM-dd"; nil = a someday plan (never away).
    let startDay: String?
    /// Planned last day (the return day counts as away); nil = no return date = one day.
    let endDay: String?
    /// `kind == .trip`. A day trip is still a trip: it is one day long.
    let isTrip: Bool
    let isArchived: Bool
    let isTraveller: Bool
}

/// A member's own early start / early end for one trip (`fam_trip_mode_overrides`).
struct TripModeOverrideDays: Equatable {
    let tripID: String
    let startsOn: String?
    let endsOn: String?
}

/// The days a trip is away for one person, after any override.
struct TripModeWindow: Equatable {
    let tripID: String
    let plannedStart: String
    let plannedEnd: String
    /// First and last away day, both included.
    let start: String
    let end: String

    var startedEarly: Bool { start != plannedStart }
    var endedEarly: Bool { end != plannedEnd }
    var totalDays: Int { (TripModeDay.daysBetween(start, end) ?? 0) + 1 }

    /// 1-based day within the window, nil when `today` is outside it.
    func dayNumber(on today: String) -> Int? {
        guard let from = TripModeDay.daysBetween(start, today),
              let to = TripModeDay.daysBetween(today, end), from >= 0, to >= 0 else { return nil }
        return from + 1
    }
}

enum TripModeRule {
    /// How many days before departure Trip Mode may be started by hand.
    static let maxEarlyStartDays = 7

    /// The away window of one trip, or nil when it never counts for this person (not a trip,
    /// archived, no start date, not a traveller) or an override emptied it. A stale override
    /// (out of range for the trip's current dates, e.g. the trip moved) is ignored, not applied.
    static func window(for c: TripModeCandidate, override: TripModeOverrideDays?) -> TripModeWindow? {
        guard c.isTrip, !c.isArchived, c.isTraveller,
              let plannedStart = c.startDay, let s = TripModeDay.ordinal(plannedStart) else { return nil }
        var plannedEnd = plannedStart
        if let raw = c.endDay, let e = TripModeDay.ordinal(raw), s < e { plannedEnd = raw }
        let e = TripModeDay.ordinal(plannedEnd) ?? s

        var start = plannedStart
        if let raw = override?.startsOn, let o = TripModeDay.ordinal(raw), o < s, s - o <= maxEarlyStartDays {
            start = raw
        }
        let startOrd = TripModeDay.ordinal(start) ?? s

        var end = plannedEnd
        // An end is "early" only when it falls before the planned return, and it is not stale when
        // it is at most the day before the (effective) start, which means "ended before it began".
        if let raw = override?.endsOn, let o = TripModeDay.ordinal(raw), o < e, o >= startOrd - 1 {
            end = raw
        }
        guard let endOrd = TripModeDay.ordinal(end), startOrd < endOrd + 1 else { return nil }
        return TripModeWindow(tripID: c.id, plannedStart: plannedStart, plannedEnd: plannedEnd,
                              start: start, end: end)
    }

    /// The state on `today` ("yyyy-MM-dd"). `loaded` = trips, attendees and overrides all loaded for
    /// this account; without it the answer is `unknown`. Innermost wins: of the windows that
    /// contain today, the shortest, then the latest start, then the smallest id.
    static func state(today: String, loaded: Bool, candidates: [TripModeCandidate],
                      overrides: [TripModeOverrideDays]) -> TripModeState {
        guard loaded, TripModeDay.ordinal(today) != nil else { return .unknown }
        let byTrip = Dictionary(overrides.map { ($0.tripID, $0) }, uniquingKeysWith: { _, last in last })
        var best: (TripModeWindow, Int)?
        for c in candidates {
            guard let w = window(for: c, override: byTrip[c.id]), let day = w.dayNumber(on: today) else { continue }
            guard let current = best?.0 else { best = (w, day); continue }
            if isInner(w, than: current) { best = (w, day) }
        }
        guard let (w, day) = best else { return .home }
        return .away(TripModeAway(dayNumber: day, totalDays: w.totalDays, window: w))
    }

    private static func isInner(_ a: TripModeWindow, than b: TripModeWindow) -> Bool {
        if a.totalDays != b.totalDays { return a.totalDays < b.totalDays }
        if a.start != b.start { return (TripModeDay.ordinal(a.start) ?? 0) > (TripModeDay.ordinal(b.start) ?? 0) }
        return a.tripID < b.tripID
    }
}
