import SwiftUI
import AppShellKit

/// The hero: the plan she is on in Trip Mode, else the next one. The text sits UNDER the
/// cover, so there is no fixed height to clip at accessibility text sizes (redesign H1).
struct HomeHero: View {
    let trip: Trip
    /// "Day N of M" while Trip Mode is on for this plan.
    let tripModeAway: TripModeAway?
    let open: () -> Void

    @Environment(TripsStore.self) private var trips
    @Environment(FamilyStore.self) private var family
    @Environment(DashboardStore.self) private var dashboard
    @Environment(\.dynamicTypeSize) private var typeSize

    private var wording: CountdownWording.Result { trip.countdownWording }
    private var isOnIt: Bool { wording.isUnderWay || tripModeAway?.tripID == trip.id.uuidString }
    private var destination: String? {
        trips.destination(for: trip)?.name ?? trip.destination?.nilIfBlank
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                cover
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    statusRow
                    Text(trip.name).font(.title2.bold()).foregroundStyle(FamilyPalette.ink)
                        .multilineTextAlignment(.leading)
                    if let destination {
                        Text(destination).font(.subheadline).foregroundStyle(.secondary)
                    }
                    bigCount
                    facts
                    if let packingText { fact("bag", packingText) }
                    if let names = trip.travelers, !names.isEmpty { going(names) }
                    HomeHeroWeather(trip: trip, destinationName: destination)
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .horizonCard()
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens the plan")
        .task(id: trip.id) {
            if trip.kind.isTravel { await dashboard.loadPacking(tripID: trip.id) }
        }
    }

    /// Nil (nothing drawn) until the count is known, and when there is nothing to pack.
    private var packingText: String? {
        guard trip.kind.isTravel else { return nil }
        return dashboard.packingCounts[trip.id]?.heroText
    }

    /// Chip, status and chevron on one row; stacked at accessibility sizes so nothing squeezes.
    private var statusRow: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.s))
                                                  : AnyLayout(HStackLayout(spacing: Theme.Spacing.s))
        return layout {
            KindChip(.itinerary, isOnIt ? "On this trip" : "Next trip", symbol: trip.kind.systemImage)
            Text(trip.status.label(for: trip.kind))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
    }

    // MARK: Cover

    /// A cover photo at a fixed SHAPE (not a fixed height), or brand arcs when there is none.
    @ViewBuilder
    private var cover: some View {
        if let url = trip.coverPhotoURL?.nilIfBlank {
            Color.clear
                .aspectRatio(2.4, contentMode: .fit)
                .overlay {
                    CoverImage(cover: url, focus: UnitPoint(x: trip.coverFocusX, y: trip.coverFocusY)) {
                        BrandArcs(symbol: trip.kind.systemImage)
                    }
                }
                .clipped()
        } else {
            BrandArcs(symbol: trip.kind.systemImage)
                .aspectRatio(4, contentMode: .fit)
                .clipped()
        }
    }

    // MARK: Count

    /// "in / 69 / days", "Day 2 / of 3", "Today". Stacks at accessibility sizes.
    private var bigCount: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                                  : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
        return layout {
            if let p = wording.prefix { Text(p).font(.title3).foregroundStyle(.secondary) }
            Text(wording.number).font(.system(.largeTitle, design: .rounded).weight(.bold))
                .foregroundStyle(FamilyPalette.ink)
                .contentTransition(.numericText())
            if let u = wording.unit { Text(u).font(.title3).foregroundStyle(.secondary) }
        }
        .accessibilityHidden(true)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let when = dateRange {
                fact("calendar", [when, trip.lengthLabel].compactMap { $0 }.joined(separator: " · "))
            }
            if let time = TimeOfDay.label(trip.startTime) {
                fact("clock", "Starts \(time)")
            }
        }
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).font(.subheadline).foregroundStyle(FamilyPalette.ink)
        }
    }

    private var dateRange: String? {
        guard let start = trip.departDate else { return nil }
        let f = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day()
        guard let end = trip.returnDate, end != start else { return start.formatted(f) }
        return "\(start.formatted(f)) to \(end.formatted(f))"
    }

    // MARK: Who is going

    private func going(_ names: [String]) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            HStack(spacing: -8) {
                ForEach(Array(names.prefix(5)), id: \.self) { name in
                    PersonAvatar(name: name, avatarURL: family.members.first { $0.name == name }?.avatarURL, size: 28)
                        .overlay(Circle().stroke(Theme.Colors.card, lineWidth: 2))
                }
            }
            Text("\(names.count) going").font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    private var accessibilityText: String {
        var parts = [isOnIt ? "On this trip" : "Next trip", trip.name]
        if let destination { parts.append(destination) }
        if let away = tripModeAway, away.tripID == trip.id.uuidString {
            parts.append("Trip Mode on, day \(away.dayNumber) of \(away.totalDays)")
        } else {
            parts.append(wording.text)
        }
        if let when = dateRange { parts.append(when) }
        if let length = trip.lengthLabel { parts.append(length) }
        if let packingText { parts.append(packingText) }
        if let time = TimeOfDay.label(trip.startTime) { parts.append("starts \(time)") }
        if let n = trip.travelers?.count, n > 0 { parts.append("\(n) going") }
        return parts.joined(separator: ", ")
    }
}

/// The no-cover header: concentric brand arcs and the plan's own icon. Decorative.
struct BrandArcs: View {
    var symbol: String

    var body: some View {
        Theme.Colors.brand.opacity(0.14)
            .overlay(alignment: .trailing) {
                ZStack {
                    ForEach(0..<4, id: \.self) { i in
                        Circle().stroke(Theme.Colors.brand.opacity(0.22 - Double(i) * 0.04), lineWidth: 2)
                            .frame(width: 70 + CGFloat(i) * 56, height: 70 + CGFloat(i) * 56)
                    }
                }
                .offset(x: 60)
            }
            .overlay(alignment: .leading) {
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Theme.Colors.brand)
                    .padding(Theme.Spacing.m)
            }
            .accessibilityHidden(true)
    }
}
