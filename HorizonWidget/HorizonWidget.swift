import SwiftUI
import WidgetKit

/// Small Home Screen widget: the next plan or countdown and how many days are
/// left (horizon#3). It reads only the snapshot the app writes to the app group
/// (`HorizonWidgetSnapshot`); it never signs in. `disfavoredLocations` is left
/// unset on purpose, so the system may offer it everywhere a small widget fits.
@main
struct HorizonWidgetBundle: WidgetBundle {
    var body: some Widget {
        NextUpWidget()
    }
}

struct NextUpWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HorizonWidgetSnapshot.widgetKind, provider: NextUpProvider()) { entry in
            NextUpView(entry: entry)
                .containerBackground(for: .widget) { NextUpBackground() }
                .widgetURL(entry.link)
        }
        .configurationDisplayName("Next Up")
        .description("Days until your next trip or countdown.")
        .supportedFamilies([.systemSmall])
        // The trip name and "Day N" say where she is: not on a locked device.
        .disfavoredLocations([.standBy, .lockScreen], for: [.systemSmall])
    }
}

struct NextUpEntry: TimelineEntry {
    let date: Date
    let display: HorizonWidgetSnapshot.Display

    var link: URL? {
        switch display {
        case .countdown(let item, _, _, _): return item.link.flatMap { URL(string: $0) }
        case .tripDay(let mode, _, _, _):   return mode.link.flatMap { URL(string: $0) }
        default:                            return nil
        }
    }
}

struct NextUpProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextUpEntry {
        NextUpEntry(date: Date(), display: .countdown(item: Self.sample, daysAway: 12, daysLeft: nil, stale: false))
    }

    func getSnapshot(in context: Context, completion: @escaping (NextUpEntry) -> Void) {
        if context.isPreview, HorizonWidgetSnapshot.read() == nil {
            completion(placeholder(in: context))
            return
        }
        completion(entry(at: Date(), snapshot: HorizonWidgetSnapshot.read()))
    }

    /// One entry now and one at each of the next 7 midnights, so the count
    /// rolls over on its own; the app reloads the timeline whenever its rows
    /// change, and `.atEnd` asks again after a week.
    func getTimeline(in context: Context, completion: @escaping (Timeline<NextUpEntry>) -> Void) {
        let snapshot = HorizonWidgetSnapshot.read()
        let now = Date()
        let dates = [now] + HorizonWidgetSnapshot.nextMidnights(after: now, count: 7)
        completion(Timeline(entries: dates.map { entry(at: $0, snapshot: snapshot) }, policy: .atEnd))
    }

    private func entry(at date: Date, snapshot: HorizonWidgetSnapshot?) -> NextUpEntry {
        NextUpEntry(date: date, display: HorizonWidgetSnapshot.display(snapshot, at: date))
    }

    static let sample = HorizonWidgetSnapshot.Item(
        id: "sample", title: "Maui", day: HorizonWidgetSnapshot.dayString(Date()), endDay: nil,
        badge: "Trip", systemImage: "airplane", link: nil)
}

// MARK: - Views

private let brand = Color.horizonBrand

private struct NextUpBackground: View {
    var body: some View {
        LinearGradient(colors: [brand, brand.opacity(0.72)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct NextUpView: View {
    let entry: NextUpEntry

    var body: some View {
        switch entry.display {
        case .signedOut:
            message(symbol: "sun.horizon.fill", title: "Horizon", detail: "Open Horizon to sign in.")
        case .empty(let stale):
            message(symbol: "sun.horizon.fill", title: "Nothing coming up",
                    detail: stale ? "Open Horizon to refresh." : "Plan something in Horizon.")
        case .countdown(let item, let daysAway, let daysLeft, let stale):
            countdown(item: item, daysAway: daysAway, daysLeft: daysLeft, stale: stale)
        case .tripDay(let mode, let day, let total, let stale):
            tripDay(mode: mode, day: day, total: total, stale: stale)
        }
    }

    private func tripDay(mode: HorizonWidgetSnapshot.TripMode, day: Int, total: Int, stale: Bool) -> some View {
        let labels = HorizonWidgetSnapshot.tripDayLabels(day: day, total: total)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: "airplane.departure")
                Text("TRIP MODE").lineLimit(1)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white.opacity(0.85))

            Spacer(minLength: 0)

            Text(labels.big)
                // Fixed size on purpose, like the countdown numeral: a graphic on a fixed canvas.
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .contentTransition(.numericText())
            Text(labels.caption)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)

            Text(mode.title)
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.8)

            if stale {
                Text("Open Horizon to refresh")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .privacySensitive()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Trip Mode on, day \(day) of \(total), \(mode.title)")
    }

    private func countdown(item: HorizonWidgetSnapshot.Item, daysAway: Int, daysLeft: Int?, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: item.systemImage)
                Text(item.badge.uppercased())
                    .lineLimit(1)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white.opacity(0.85))

            Spacer(minLength: 0)

            if !prefix(daysAway: daysAway, daysLeft: daysLeft).isEmpty {
                Text(prefix(daysAway: daysAway, daysLeft: daysLeft))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            Text(bigNumber(daysAway: daysAway, daysLeft: daysLeft))
                // Fixed size on purpose: the widget canvas is fixed, minimumScaleFactor already shrinks it, and the numeral is a graphic.
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .contentTransition(.numericText())
            if !caption(daysAway: daysAway, daysLeft: daysLeft).isEmpty {
                Text(caption(daysAway: daysAway, daysLeft: daysLeft))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }

            Text(item.title)
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.8)

            if stale {
                Text("Open Horizon to refresh")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func bigNumber(daysAway: Int, daysLeft: Int?) -> String {
        HorizonWidgetSnapshot.labels(daysAway: daysAway, daysLeft: daysLeft).big
    }

    private func prefix(daysAway: Int, daysLeft: Int?) -> String {
        HorizonWidgetSnapshot.labels(daysAway: daysAway, daysLeft: daysLeft).prefix
    }

    private func caption(daysAway: Int, daysLeft: Int?) -> String {
        HorizonWidgetSnapshot.labels(daysAway: daysAway, daysLeft: daysLeft).caption
    }

    private func message(symbol: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).font(.title2)
            Spacer(minLength: 0)
            Text(title).font(.headline).lineLimit(2)
            Text(detail).font(.caption).foregroundStyle(.white.opacity(0.85)).lineLimit(3)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
