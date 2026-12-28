import SwiftUI
import AppShellKit

// Redesign H2: what Home opens besides a plan: a booking's read view, "Do next", and the Trip Mode card.

/// The booking a Home row opened, with the plan it belongs to.
struct HomeBookingContext: Identifiable, Equatable {
    let reservation: Reservation
    let trip: Trip
    var id: UUID { reservation.id }
}

/// One `TripDetailStore` per plan Home has touched (a booking's edit and delete, a ticked to-do), made
/// on first use and loaded only when something needs the plan's rows. Not observed: nothing re-renders
/// from this holder, only from the stores in it.
@MainActor
final class HomeTripStores {
    private var stores: [UUID: TripDetailStore] = [:]

    func store(for tripID: UUID, member: FamilyMember?) -> TripDetailStore {
        let store = stores[tripID] ?? TripDetailStore(tripID: tripID)
        stores[tripID] = store
        if let member { store.currentMember = member }
        return store
    }
}

/// The root sheet for a booking opened from Home: the shared `BookingDetailView`, over the plan's
/// own store. Edit and Delete write rows built from the store's copy of the plan, so both start
/// from a fresh load and refuse (reporting why) when it fails; what the sheet shows, and what the
/// editor opens with, is the store's row, not the dashboard's cached one.
struct HomeBookingSheet: View {
    let context: HomeBookingContext
    let store: TripDetailStore
    /// Hands the FRESH reservation to the host, which opens the editor from this sheet's dismissal.
    let onEdit: (Reservation) -> Void
    let onDeleted: () -> Void
    let onOpenTrip: () -> Void

    @State private var preparingEdit = false

    private var current: Reservation {
        store.reservations.first { $0.id == context.reservation.id } ?? context.reservation
    }

    var body: some View {
        BookingDetailView(
            reservation: current, tripName: context.trip.name,
            screenshots: store.documents.filter { $0.reservationID == context.reservation.id && $0.isImage },
            onEdit: { Task { await prepareEdit() } },
            isPreparingEdit: preparingEdit,
            onDelete: {
                // Delete also clears the booking's itinerary entries, which needs the plan's rows.
                guard await store.loadFresh() else {
                    ActionErrors.shared.report("Couldn't delete the booking. The plan didn't load. Try again.")
                    return
                }
                await store.deleteReservation(current)
                onDeleted()
            },
            onOpenTrip: onOpenTrip)
        .task { await store.load() }
    }

    private func prepareEdit() async {
        guard !preparingEdit else { return }
        preparingEdit = true
        defer { preparingEdit = false }
        guard await store.loadFresh() else {
            ActionErrors.shared.report("Couldn't open the booking to edit. The plan didn't load. Try again.")
            return
        }
        guard let fresh = store.reservations.first(where: { $0.id == context.reservation.id }) else {
            ActionErrors.shared.report("This booking is no longer on the plan.")
            return
        }
        onEdit(fresh)
    }
}

// MARK: - Do next

/// "Do next": the open to-dos across her upcoming plans, soonest due first, tickable here.
/// Each row is two Buttons: the circle ticks the to-do, the text opens its plan. A tick offers
/// Undo for a few seconds (`undoable`).
struct HomeDoNextCard: View {
    let doNext: HomeDoNext
    let ticking: Set<UUID>
    let undoable: HomeDoNextItem?
    let tick: (HomeDoNextItem) -> Void
    let undo: () -> Void
    let openPlan: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(kind: .itinerary, title: "Do next",
                          count: doNext.totalOpen > 0 ? "\(doNext.totalOpen)" : nil)
            VStack(spacing: 0) {
                ForEach(doNext.items) { item in
                    row(item)
                    if item.id != doNext.items.last?.id { Divider() }
                }
                if let undoable {
                    if !doNext.items.isEmpty { Divider() }
                    HStack(spacing: Theme.Spacing.s) {
                        Text("Done: \(undoable.todo.title)").font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer(minLength: Theme.Spacing.s)
                        Button("Undo", action: undo)
                            .buttonStyle(.borderless).font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                }
                if doNext.moreCount > 0 {
                    Divider()
                    Text("\(doNext.moreCount) more on your plans")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .horizonCard()
        }
    }

    private func row(_ item: HomeDoNextItem) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            Button { tick(item) } label: {
                Image(systemName: ticking.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(Theme.Colors.brand)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(ticking.contains(item.id))
            .accessibilityLabel("Mark \(item.todo.title) done")
            Button { openPlan(item.tripID) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.todo.title).font(.body.weight(.semibold)).foregroundStyle(FamilyPalette.ink)
                        .multilineTextAlignment(.leading)
                    Text(subtitle(item)).font(.subheadline)
                        .foregroundStyle(item.isOverdue ? Color.red : Color.secondary)
                        .multilineTextAlignment(.leading)
                }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button { tick(item) } label: { Label("Mark done", systemImage: "checkmark.circle") }
                Button { openPlan(item.tripID) } label: { Label("Open plan", systemImage: "airplane") }
            }
            .accessibilityLabel("\(item.todo.title), \(subtitle(item))")
            .accessibilityHint("Opens the plan")
        }
    }

    private func subtitle(_ item: HomeDoNextItem) -> String {
        [dueText(item), item.tripName].compactMap { $0 }.joined(separator: " · ")
    }

    private func dueText(_ item: HomeDoNextItem) -> String? {
        guard let due = item.dueInDays else { return nil }
        switch due {
        case ..<(-1): return "Overdue by \(-due) days"
        case -1:      return "Overdue"
        case 0:       return "Due today"
        case 1:       return "Due tomorrow"
        default:      return "Due in \(due) days"
        }
    }
}

// MARK: - Trip Mode on Home

/// While she is away: the shared Trip Mode card (day N of M, End asks first) and what is booked
/// for the rest of today. Each booking row is one Button that opens its read view.
struct HomeTripModeSection: View {
    let trip: Trip
    let today: [Reservation]
    let openBooking: (Reservation) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At accessibility sizes the tile stacks above the text, so the time gets the full width.
        let rowLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.s))
            : AnyLayout(HStackLayout(spacing: Theme.Spacing.s + 4))
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            TripModeCard(trip: trip)
            if !today.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Later today").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .textCase(.uppercase).accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 4)
                    ForEach(today) { r in
                        Button { openBooking(r) } label: {
                            HStack(spacing: Theme.Spacing.s + 4) {
                                rowLayout {
                                    KindIconTile(.booking, symbol: r.type.systemImage)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(r.title.isEmpty ? r.type.label : r.title)
                                            .font(.body.weight(.semibold)).foregroundStyle(FamilyPalette.ink)
                                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                            .multilineTextAlignment(.leading)
                                        if let at = r.startAt, BookingTime.hasTime(at) {
                                            Text(at.formatted(.dateTime.hour().minute()))
                                                .font(.subheadline).foregroundStyle(.secondary)
                                                .lineLimit(1).minimumScaleFactor(0.6)
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary).accessibilityHidden(true)
                            }
                            .padding(.vertical, 6)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the booking")
                        if r.id != today.last?.id { Divider() }
                    }
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .horizonCard()
            }
        }
    }
}
