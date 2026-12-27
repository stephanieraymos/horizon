import SwiftUI
import AppShellKit

/// The "Looking back" rail: the last trip, nights away this year against last, and how much of
/// this month and year has gone. No vacation balance and no trend: neither has data yet (B9, B11).
struct LookingBack: View {
    let data: HomeLookingBack
    let todayOrdinal: Int
    let openTrip: (Trip) -> Void

    @AppStorage("countdowns.showPeriods") private var showPeriods = true
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 220

    private var hasCards: Bool { data.hasAnything || showPeriods }

    var body: some View {
        if hasCards {
            VStack(alignment: .leading, spacing: Theme.Spacing.s + 4) {
                SectionHeader(kind: .itinerary, title: "Looking back")
                TopPinnedHorizontalScrollView {
                    HStack(alignment: .top, spacing: Theme.Spacing.s + 4) {
                        if let trip = data.lastTrip { lastTrip(trip) }
                        if data.nightsThisYear > 0 || data.nightsLastYear > 0 { nightsAway }
                        if showPeriods {
                            period("This month", symbol: "moon", fraction: monthFraction, caption: monthCaption)
                            period("This year", symbol: "globe", fraction: yearFraction, caption: yearCaption)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: Cards

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) { content() }
            .padding(Theme.Spacing.m)
            .frame(width: cardWidth, alignment: .leading)
            .horizonCard()
    }

    private func head(_ title: String, _ kind: DataKind, symbol: String? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol ?? kind.symbol).accessibilityHidden(true)
            Text(title)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(kind.color)
    }

    private func lastTrip(_ trip: Trip) -> some View {
        Button { openTrip(trip) } label: {
            card {
                head("Last trip", .itinerary, symbol: "clock.arrow.circlepath")
                Text(trip.name).font(.headline).foregroundStyle(FamilyPalette.ink).lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(lastTripCaption(trip)).font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the plan")
    }

    private func lastTripCaption(_ trip: Trip) -> String {
        let cal = Calendar.current
        let f = Date.FormatStyle().month(.abbreviated).day()
        var parts: [String] = []
        if let start = trip.departDate {
            if let end = trip.returnDate, end != start {
                let sameMonth = cal.isDate(start, equalTo: end, toGranularity: .month)
                let endText = sameMonth ? end.formatted(.dateTime.day()) : end.formatted(f)
                parts.append("\(start.formatted(f)) to \(endText)")
            } else {
                parts.append(start.formatted(f))
            }
        }
        if let length = trip.lengthLabel { parts.append(length) }
        let ago = CountdownWording.describe(
            today: todayOrdinal,
            start: trip.departDate.map { CountdownWording.ordinal(of: $0, calendar: cal) },
            end: trip.returnDate.map { CountdownWording.ordinal(of: $0, calendar: cal) }).text
        parts.append(ago)
        return parts.joined(separator: " · ")
    }

    private var nightsAway: some View {
        let year = Calendar.current.component(.year, from: Date())
        let diff = data.nightsThisYear - data.nightsLastYear
        var caption = "\(data.tripsThisYear) trip\(data.tripsThisYear == 1 ? "" : "s")"
        if data.nightsLastYear > 0 {
            if diff > 0 { caption += " · \(diff) more night\(diff == 1 ? "" : "s") than \(year - 1)" }
            else if diff < 0 { caption += " · \(-diff) fewer night\(diff == -1 ? "" : "s") than \(year - 1)" }
            else { caption += " · same as \(year - 1)" }
        }
        return card {
            head("This year", .itinerary, symbol: "chart.line.uptrend.xyaxis")
            Text("\(data.nightsThisYear) night\(data.nightsThisYear == 1 ? "" : "s") away")
                .font(.headline).foregroundStyle(FamilyPalette.ink)
            Text(caption).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func period(_ title: String, symbol: String, fraction: Double, caption: String) -> some View {
        card {
            head(title, .countdown, symbol: symbol)
            Text(caption).font(.headline).foregroundStyle(FamilyPalette.ink)
            HorizonProgressBar(kind: .countdown, fraction: fraction)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Month and year

    private var monthParts: (day: Int, of: Int) {
        let cal = Calendar.current, now = Date()
        return (cal.component(.day, from: now), cal.range(of: .day, in: .month, for: now)?.count ?? 30)
    }
    private var yearParts: (day: Int, of: Int) {
        let cal = Calendar.current, now = Date()
        return (cal.ordinality(of: .day, in: .year, for: now) ?? 1, cal.range(of: .day, in: .year, for: now)?.count ?? 365)
    }
    private var monthFraction: Double { Double(monthParts.day) / Double(max(monthParts.of, 1)) }
    private var yearFraction: Double { Double(yearParts.day) / Double(max(yearParts.of, 1)) }
    private var monthCaption: String { "Day \(monthParts.day) of \(monthParts.of)" }
    private var yearCaption: String { "Day \(yearParts.day) of \(yearParts.of)" }
}
