import AppShellKit
import SwiftUI

/// What the hero's weather line shows, decided on civil-day ordinals (redesign H2).
enum HomeWeatherPlan: Equatable {
    /// The forecast reaches the plan: days from today (ordinal offsets, 0 = today) to fetch.
    case forecast(firstOffset: Int, lastOffset: Int)
    /// Too far off for a forecast: typical weather for the dates, and the days until it opens.
    case typical(opensInDays: Int)
    /// Over, or no dates: nothing is shown.
    case none

    static func decide(startOrd: Int?, endOrd: Int?, todayOrd: Int,
                       windowDays: Int = WeatherService.forecastWindowDays) -> HomeWeatherPlan {
        guard let startOrd else { return .none }
        let end = endOrd ?? startOrd
        if end < todayOrd { return .none }
        let toStart = startOrd - todayOrd
        if toStart > windowDays { return .typical(opensInDays: toStart - windowDays) }
        let first = toStart < 0 ? 0 : toStart
        let lastWanted = end - todayOrd
        let last = lastWanted > windowDays ? windowDays : lastWanted
        return .forecast(firstOffset: first, lastOffset: last)
    }
}

/// One line summarising some days of weather: average high and low, and the commonest sky.
struct HomeWeatherSummary: Equatable {
    let high: Int
    let low: Int
    let symbol: String
    let summary: String
    /// Highest chance of rain among the days, when known.
    let rainChance: Int?

    static func make(_ days: [DailyWeather]) -> HomeWeatherSummary? {
        guard !days.isEmpty else { return nil }
        let n = Double(days.count)
        let high = Int((days.reduce(0) { $0 + $1.tempMax } / n).rounded())
        let low = Int((days.reduce(0) { $0 + $1.tempMin } / n).rounded())
        var counts: [Int: Int] = [:]
        for d in days { counts[d.code, default: 0] += 1 }
        // Most common code; the lower code wins a tie so the result is stable.
        let top = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.first?.key ?? days[0].code
        let sample = days.first { $0.code == top } ?? days[0]
        let rain = days.compactMap(\.precipProbability).sorted().last
        return HomeWeatherSummary(high: high, low: low, symbol: sample.symbol, summary: sample.summary,
                                  rainChance: rain)
    }
}

/// In-memory weather answers for Home, so a remount (the sidebar shell remounts Home on every tap)
/// never refetches within `ttl`.
@MainActor
enum HomeWeatherCache {
    private static var entries: [String: (at: Date, days: [DailyWeather])] = [:]
    static let ttl: TimeInterval = 6 * 3600

    static func days(for key: String) -> [DailyWeather]? {
        guard let e = entries[key], Date().timeIntervalSince(e.at) < ttl else { return nil }
        return e.days
    }

    static func store(_ days: [DailyWeather], for key: String) { entries[key] = (Date(), days) }

    static func clear() { entries = [:] }
}

/// The hero's weather line: the forecast when it reaches the plan, else typical weather for the
/// dates and when the forecast opens. Anything it cannot work out is omitted (no placeholder).
struct HomeHeroWeather: View {
    let trip: Trip
    let destinationName: String?

    private enum Phase: Equatable {
        case idle
        case forecast(HomeWeatherSummary, place: String?)
        case typical(HomeWeatherSummary, opensInDays: Int)
    }
    @State private var phase: Phase = .idle

    var body: some View {
        Group {
            switch phase {
            case .idle:
                EmptyView()
            case .forecast(let s, let place):
                line(s, caption: ["Forecast", place].compactMap { $0 }.joined(separator: " · "))
            case .typical(let s, let opens):
                line(s, caption: "Typical for these dates. Forecast opens in \(opens) \(opens == 1 ? "day" : "days").")
            }
        }
        .task(id: taskKey) { await load() }
    }

    private func line(_ s: HomeWeatherSummary, caption: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: s.symbol).symbolRenderingMode(.multicolor).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(s.summary), \(s.high)° / \(s.low)°" + (s.rainChance.map { $0 >= 20 ? ", \($0)% rain" : "" } ?? ""))
                    .font(.subheadline).foregroundStyle(FamilyPalette.ink)
                Text(caption).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var taskKey: String {
        "\(trip.id)|\(destinationName ?? "")|\(trip.departDate?.timeIntervalSince1970 ?? 0)|\(trip.returnDate?.timeIntervalSince1970 ?? 0)"
    }

    private func load() async {
        let cal = Calendar.current
        let todayOrd = CountdownWording.ordinal(of: Date(), calendar: cal)
        func ord(_ d: Date) -> Int { CountdownWording.ordinal(of: d, calendar: cal) }
        let plan = HomeWeatherPlan.decide(startOrd: trip.departDate.map(ord), endOrd: trip.returnDate.map(ord),
                                          todayOrd: todayOrd)
        if case .none = plan { phase = .idle; return }
        guard let query = destinationName?.nilIfBlank, let depart = trip.departDate else {
            phase = .idle
            return
        }
        let today = cal.startOfDay(for: Date())
        func day(_ offset: Int) -> Date { cal.date(byAdding: .day, value: offset, to: today) ?? today }

        switch plan {
        case .none:
            phase = .idle
        case .forecast(let first, let last):
            let key = "f|\(query.lowercased())|\(todayOrd + first)|\(todayOrd + last)"
            var days = HomeWeatherCache.days(for: key)
            var name: String?
            if days == nil {
                guard let geo = await WeatherService.geocode(query), !Task.isCancelled else { phase = .idle; return }
                let fetched = await WeatherService.dailyForecast(latitude: geo.latitude, longitude: geo.longitude,
                                                                 start: day(first), end: day(last))
                guard !Task.isCancelled else { return }
                if !fetched.isEmpty { HomeWeatherCache.store(fetched, for: key) }
                days = fetched
                name = geo.name
            }
            if let s = days.flatMap(HomeWeatherSummary.make) { phase = .forecast(s, place: name) } else { phase = .idle }
        case .typical(let opens):
            // The same dates a year earlier (the archive), capped at a week, as the typical weather.
            let startDay = cal.startOfDay(for: depart)
            let spanDays = min(max((trip.returnDate.map(ord) ?? ord(depart)) - ord(depart), 0), 6)
            guard let from = cal.date(byAdding: .year, value: -1, to: startDay),
                  let to = cal.date(byAdding: .day, value: spanDays, to: from) else { phase = .idle; return }
            let key = "t|\(query.lowercased())|\(ord(from))|\(ord(to))"
            var days = HomeWeatherCache.days(for: key)
            if days == nil {
                guard let geo = await WeatherService.geocode(query), !Task.isCancelled else { phase = .idle; return }
                let fetched = await WeatherService.dailyHistory(latitude: geo.latitude, longitude: geo.longitude,
                                                                start: from, end: to)
                guard !Task.isCancelled else { return }
                if !fetched.isEmpty { HomeWeatherCache.store(fetched, for: key) }
                days = fetched
            }
            if let s = days.flatMap(HomeWeatherSummary.make) { phase = .typical(s, opensInDays: opens) } else { phase = .idle }
        }
    }
}
