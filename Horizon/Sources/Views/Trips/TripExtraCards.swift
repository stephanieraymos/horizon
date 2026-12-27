import SwiftUI

/// The Overview's extra cards: Wrap up (finished), Today (under way) and the tool tiles. Each
/// element has one gesture: a plain Button.

/// A card further down the Overview that a tile scrolls to.
enum OverviewAnchor: String, Hashable { case people, weather }

/// A day's sky and high, as text with an icon. Unknown days draw nothing (the caller passes none).
struct DayWeatherChip: View {
    let day: DailyWeather

    var body: some View {
        KindChip(.weather, "\(Int(day.tempMax.rounded()))° \(day.summary)", symbol: day.symbol)
    }
}

struct WrapUpCard: View {
    let rows: [WrapUpRow]
    let open: (TripPageTab) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(kind: .itinerary, title: "Wrap up")
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider() }
                Button { open(row.tab) } label: {
                    HStack(spacing: Theme.Spacing.s) {
                        KindIconTile(kind(row), size: 30)
                        Text(row.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens \(row.tab.title)")
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }

    private func kind(_ row: WrapUpRow) -> DataKind {
        switch row.kind {
        case .todos:   .todo
        case .packing: .packing
        case .spend:   .money
        }
    }
}

struct TodayCard: View {
    let date: Date
    let rows: [ItineraryRow]
    let weather: DailyWeather?
    let toggle: (ItineraryRow) -> Void
    let edit: (ItineraryRow) -> Void
    let add: () -> Void
    let allDays: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(kind: .itinerary, title: "Today",
                          meta: date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()),
                          add: add)
            if let weather { DayWeatherChip(day: weather) }
            if rows.isEmpty {
                Text("Nothing planned today.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider() }
                    rowView(row)
                }
            }
            Divider()
            Button(action: allDays) {
                Label("All days", systemImage: "calendar")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DataKind.itinerary.color)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the itinerary")
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }

    private func rowView(_ row: ItineraryRow) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            // Folded sibling bookings have no checkbox: one tick can't mean two bookings.
            if row.folded.isEmpty {
                Button { toggle(row) } label: {
                    Image(systemName: row.isDone ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(row.isDone ? DataKind.todo.color : Color.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(row.title), \(row.isDone ? "done" : "not done")")
                .accessibilityHint("Double-tap to change")
            }
            Button { edit(row) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text([ItineraryTime.display(row.activity.time) ?? "All day", row.meal?.slot.label]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(DataKind.itinerary.color)
                    Text(row.title).font(.subheadline.weight(.medium))
                        .foregroundStyle(row.isDone ? Color.secondary : Color.primary)
                        .strikethrough(row.isDone)
                        .multilineTextAlignment(.leading)
                    if let place = row.activity.locationName?.nilIfBlank {
                        Text(place).font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the editor")
        }
    }
}

/// Tiles in two columns, one at accessibility text sizes.
struct TripToolGrid: View {
    let title: String
    let tiles: [TripToolTile]
    let open: (TripToolTile) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var rows: [[TripToolTile]] {
        let per = typeSize.isAccessibilitySize ? 1 : 2
        return stride(from: 0, to: tiles.count, by: per).map { i in
            Array(tiles.dropFirst(i).prefix(per))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(rows, id: \.first?.id) { row in
                HStack(alignment: .top, spacing: Theme.Spacing.s) {
                    ForEach(row) { tile in button(tile) }
                    // An odd last tile keeps the column width.
                    if row.count == 1 && !typeSize.isAccessibilitySize {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func button(_ tile: TripToolTile) -> some View {
        Button { open(tile) } label: {
            HStack(spacing: Theme.Spacing.s) {
                KindIconTile(tile.tool.kind, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tile.tool.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    if let value = tile.value {
                        Text(value).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(Theme.Spacing.s)
            .frame(maxWidth: .infinity, minHeight: 56, maxHeight: .infinity, alignment: .leading)
            .horizonCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
