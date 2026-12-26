import SwiftUI

/// What a booking card can do. Closures, so the card never owns a presenter (a row that
/// scrolls away takes its sheet with it); `TripDetailView` owns every sheet and dialog.
struct BookingActions {
    var open: (Reservation) -> Void
    var edit: (Reservation) -> Void
    var addToCalendar: (Reservation) -> Void
    var copyConfirmation: (String) -> Void
    var directions: (URL) -> Void
    var delete: (Reservation) -> Void
}

/// The context menu both a single card and each row of a sibling card carry. Plain `Button`s only.
struct BookingContextMenu: View {
    let reservation: Reservation
    let actions: BookingActions

    var body: some View {
        Button("Open", systemImage: "ticket") { actions.open(reservation) }
        Button("Edit", systemImage: "pencil") { actions.edit(reservation) }
        if let conf = reservation.confirmationNumber?.nilIfBlank {
            Button("Copy confirmation number", systemImage: "doc.on.doc") { actions.copyConfirmation(conf) }
        }
        if let url = BookingFacts.directionsURL(for: reservation) {
            Button("Directions", systemImage: "map") { actions.directions(url) }
        }
        if reservation.startAt != nil {
            Button("Add to Calendar", systemImage: "calendar.badge.plus") { actions.addToCalendar(reservation) }
        }
        Button("Delete", systemImage: "trash", role: .destructive) { actions.delete(reservation) }
    }
}

/// The key facts as text lines, in the order she looks for them. A missing fact draws no line.
private struct BookingFactLines: View {
    let facts: BookingFacts
    var showsWhen = true
    var showsAddress = true

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if showsWhen, let when = facts.when {
                Text(when).font(.subheadline).foregroundStyle(.secondary)
            }
            if let conf = facts.confirmation {
                Label { Text("Conf \(conf)").monospacedDigit() } icon: { Image(systemName: "number") }
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if showsAddress, let address = facts.address {
                Label(address, systemImage: "mappin.and.ellipse")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            if let line = facts.notesLine {
                Text(line).font(.footnote).foregroundStyle(.tertiary).lineLimit(1)
            }
            if facts.screenshotCount > 0 {
                KindChip(.booking, facts.screenshotCount == 1 ? "1 screenshot" : "\(facts.screenshotCount) screenshots",
                         symbol: "photo")
            }
        }
    }
}

/// One card per booking, or one per group of siblings. A single Button per tappable area
/// with a contextMenu (no tap gesture); the siblings card's header is not interactive.
struct BookingCard: View {
    let group: BookingGroup
    let screenshotCounts: [UUID: Int]
    let actions: BookingActions

    var body: some View {
        if group.isSiblings { siblingsCard } else { singleCard(group.first) }
    }

    private func facts(_ r: Reservation) -> BookingFacts {
        BookingFacts.make(r, screenshotCount: screenshotCounts[r.id] ?? 0)
    }

    private func relative(_ r: Reservation) -> String? {
        BookingFacts.relativeText(start: r.startAt, end: r.endAt)
    }

    private func singleCard(_ r: Reservation) -> some View {
        let f = facts(r)
        return Button { actions.open(r) } label: {
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                KindIconTile(.booking, symbol: r.type.systemImage)
                VStack(alignment: .leading, spacing: 3) {
                    Text(f.title).font(.headline).foregroundStyle(.primary)
                    BookingFactLines(facts: f)
                    if let rel = relative(r) { KindChip(.booking, rel) }
                }
                Spacer(minLength: Theme.Spacing.s)
                trailing(f)
            }
            .padding(Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .horizonCard()
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu { BookingContextMenu(reservation: r, actions: actions) }
        .accessibilityHint("Opens the booking")
    }

    private func trailing(_ f: BookingFacts) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let cost = f.cost { Text(cost).font(.subheadline.weight(.semibold)).foregroundStyle(.primary) }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    /// Siblings share type, place and times: the shared facts once, then one row per booking.
    private var siblingsCard: some View {
        let first = group.first
        let shared = facts(first)
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                KindIconTile(.booking, symbol: group.type.systemImage)
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.siblingsTitle).font(.headline)
                    if let when = shared.when { Text(when).font(.subheadline).foregroundStyle(.secondary) }
                    if let address = shared.address {
                        Label(address, systemImage: "mappin.and.ellipse")
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if let rel = relative(first) { KindChip(.booking, rel) }
                }
                Spacer(minLength: 0)
            }
            ForEach(group.items) { r in
                Divider()
                siblingRow(r)
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }

    private func siblingRow(_ r: Reservation) -> some View {
        let f = facts(r)
        return Button { actions.open(r) } label: {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(f.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    BookingFactLines(facts: f, showsWhen: false, showsAddress: false)
                }
                Spacer(minLength: Theme.Spacing.s)
                trailing(f)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { BookingContextMenu(reservation: r, actions: actions) }
        .accessibilityHint("Opens the booking")
    }
}
