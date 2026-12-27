import SwiftUI
import PhotosUI

/// Trip page header (redesign T1). No cover is the default look: brand arcs and the plan's kind
/// icon, with an "Add cover" button that raises a flag for `.photosPicker(isPresented:)` on the
/// page (the banner is not a picker). With a cover, Reframe (Button) and Change (PhotosPicker) are
/// separate pills with nothing layered under either. A one-day plan gets a compact header with a
/// date tile. The cover's height scales with text size instead of a fixed 170 pt.
struct TripHeader: View {
    let trip: Trip
    let destination: String?
    /// avatar URL for a traveller name (nil = initials).
    let avatarURL: (String) -> String?
    @Binding var coverItem: PhotosPickerItem?
    @Binding var showCoverPicker: Bool
    @Binding var bannerAspect: CGFloat?
    let onReframe: () -> Void
    let onAddDates: () -> Void
    let onEditStartTime: () -> Void
    let onShowPeople: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @ScaledMetric(relativeTo: .body) private var shortCoverHeight: CGFloat = 104
    @ScaledMetric(relativeTo: .body) private var coverHeight: CGFloat = 170
    @ScaledMetric(relativeTo: .body) private var compactCoverHeight: CGFloat = 110

    private var hasCover: Bool { trip.coverPhotoURL?.nilIfBlank != nil }
    private var isOneDay: Bool { TripHeaderRules.isOneDay(depart: trip.departDate, return: trip.returnDate) }

    /// PREVIEW ONLY (`-HorizonShortHeader`, Debug, compact width): a shorter header so the tabs
    /// and the first card are on the first screen. Release builds are never short.
    private var isShort: Bool {
        #if DEBUG
        DemoMode.shortHeader && hSizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        if isShort { shortHeader } else { fullHeader }
    }

    private var shortHeader: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if hasCover { cover }
            VStack(alignment: .leading, spacing: 4) {
                Text(trip.name).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                if trip.isSomeday {
                    Button("Add dates", action: onAddDates).buttonStyle(HorizonPrimaryButtonStyle())
                } else {
                    Text("\(trip.countdownText) · \(TripFormat.dateRange(trip.departDate, trip.returnDate))")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                avatars
                if !hasCover { addCoverButton }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .horizonCard()
        }
    }

    private var fullHeader: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if hasCover { cover }
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                if isOneDay { compactBlock } else { fullBlock }
                if !hasCover { addCoverButton }
            }
            .padding(Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if !hasCover { arcs } }
            .background(Theme.Colors.card)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
    }

    // MARK: Cover

    private var cover: some View {
        AdjustableCoverImage(cover: trip.coverPhotoURL,
                             focus: UnitPoint(x: trip.coverFocusX, y: trip.coverFocusY)) {
            Color.secondary.opacity(0.12)
        }
        .frame(height: isShort ? shortCoverHeight : isOneDay ? compactCoverHeight : coverHeight)
        .frame(maxWidth: .infinity)
        // Adjust Cover previews at exactly this shape (see CoverCropView).
        .onGeometryChange(for: CGFloat.self) { $0.size.width / max($0.size.height, 1) } action: {
            bannerAspect = $0
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(alignment: .bottom) {
            HStack {
                Button(action: onReframe) {
                    Label("Reframe", systemImage: "crop")
                        .labelStyle(CoverPillLabelStyle(iconOnly: typeSize.isAccessibilitySize))
                        .font(.caption2.weight(.semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, typeSize.isAccessibilitySize ? 0 : 10).padding(.vertical, 6)
                        .frame(minWidth: typeSize.isAccessibilitySize ? 44 : 0, minHeight: typeSize.isAccessibilitySize ? 44 : 0)
                        .glassSurface(in: Capsule(), fallback: .ultraThinMaterial)
                        .contentShape(Capsule())
                        .accessibilityLabel("Reframe")
                }
                .buttonStyle(.plain)
                Spacer()
                PhotosPicker(selection: $coverItem, matching: .images) {
                    Label("Change", systemImage: "camera.fill")
                        .labelStyle(CoverPillLabelStyle(iconOnly: typeSize.isAccessibilitySize))
                        .font(.caption2.weight(.semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, typeSize.isAccessibilitySize ? 0 : 10).padding(.vertical, 6)
                        .frame(minWidth: typeSize.isAccessibilitySize ? 44 : 0, minHeight: typeSize.isAccessibilitySize ? 44 : 0)
                        .glassSurface(in: Capsule(), fallback: .ultraThinMaterial)
                        .contentShape(Capsule())
                        .accessibilityLabel("Change")
                }
                .buttonStyle(.plain)
            }
            .padding(10)
        }
    }

    /// Flag only: the picker itself is `.photosPicker(isPresented:)` on the page.
    private var addCoverButton: some View {
        Button { showCoverPicker = true } label: {
            Label("Add cover", systemImage: "photo.badge.plus")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.Colors.brand)
                .padding(.vertical, 6)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Brand arcs behind the text; decorative, so a background (never a ZStack sibling).
    private var arcs: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width, y: 0)
            for (i, r) in [70.0, 120, 170, 220].enumerated() {
                var p = Path()
                p.addArc(center: c, radius: r, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
                ctx.stroke(p, with: .color(Theme.Colors.brand.opacity(0.22 - Double(i) * 0.04)), lineWidth: 2)
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Text blocks

    private var fullBlock: some View {
        // At accessibility sizes the icon sits above the name, so long words are not hyphenated.
        let titleLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.s))
            : AnyLayout(HStackLayout(spacing: 10))
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            titleLayout {
                KindIconTile(.place, symbol: trip.kind.systemImage, size: 40)
                Text(trip.name).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
            }
            pills
            if trip.isSomeday { undated } else { dated }
            avatars
        }
    }

    private var compactBlock: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .top, spacing: 12) {
                dateTile
                VStack(alignment: .leading, spacing: 4) {
                    Text(trip.name).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                    Text(trip.countdownText).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.Colors.brand)
                }
            }
            pills
            startRow
            avatars
        }
    }

    private var dateTile: some View {
        VStack(spacing: 0) {
            Text((trip.departDate ?? Date()).formatted(.dateTime.month(.abbreviated)).uppercased())
                .font(.caption2.weight(.bold))
            Text((trip.departDate ?? Date()).formatted(.dateTime.day()))
                .font(.title2.bold())
        }
        .foregroundStyle(DataKind.itinerary.glyph)
        .frame(width: 52, height: 56)
        .background(DataKind.itinerary.color, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var pills: some View {
        FlowLayout(spacing: 6) {
            if let destination { KindChip(.place, destination, symbol: "mappin.and.ellipse") }
            KindChip(.itinerary, trip.status.label(for: trip.kind), symbol: trip.status.systemImage(for: trip.kind))
        }
    }

    private var undated: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("No dates yet")
                .font(.system(.title, design: .rounded).weight(.bold))
                .foregroundStyle(.secondary)
            Button("Add dates", action: onAddDates).buttonStyle(HorizonPrimaryButtonStyle())
        }
    }

    private var dated: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(trip.countdownText)
                .font(.system(.title, design: .rounded).weight(.bold))
                .foregroundStyle(trip.isPast ? Color.secondary : Theme.Colors.brand)
            Text(TripFormat.dateRange(trip.departDate, trip.returnDate))
                .font(.headline).foregroundStyle(.secondary)
            if let length = trip.lengthLabel {
                Text(length).font(.subheadline).foregroundStyle(.secondary)
            }
            startRow
        }
    }

    /// A live clock to the second while the plan is still ahead, and the start time that makes it exact.
    @ViewBuilder private var startRow: some View {
        if let start = trip.startMoment, !trip.isPast, (trip.daysUntilDeparture ?? -1) >= 0 {
            LiveCountdown(target: start, hasExactTime: trip.startTime != nil)
            Button(action: onEditStartTime) {
                Label(TimeOfDay.label(trip.startTime).map { "Starts at \($0)" } ?? "Add a start time",
                      systemImage: "clock")
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.borderless)
        }
    }

    /// Travellers (trip kind): tap goes to Overview, where the people live.
    @ViewBuilder private var avatars: some View {
        if trip.kind.isTravel, let names = trip.travelers, !names.isEmpty {
            Button(action: onShowPeople) {
                HStack(spacing: -8) {
                    ForEach(names.prefix(6), id: \.self) { name in
                        PersonAvatar(name: name, avatarURL: avatarURL(name), size: 30)
                            .overlay(Circle().stroke(Theme.Colors.card, lineWidth: 2))
                    }
                    if names.count > 6 {
                        Text("+\(names.count - 6)").font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary).padding(.leading, 14)
                    }
                }
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(trip.kind.peopleLabel): \(names.joined(separator: ", "))")
            .accessibilityHint("Shows the overview")
        }
    }
}

/// Cover pill label: icon + title, or the icon alone at accessibility sizes (the title would wrap letter by letter).
private struct CoverPillLabelStyle: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon
        } else {
            HStack(spacing: 4) { configuration.icon; configuration.title }
        }
    }
}
