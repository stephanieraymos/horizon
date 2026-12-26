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
/// own store, which loads when the sheet opens (its screenshots, and the rows Edit and Delete need).
struct HomeBookingSheet: View {
    let context: HomeBookingContext
    let store: TripDetailStore
    let onEdit: () -> Void
    let onDeleted: () -> Void
    let onOpenTrip: () -> Void

    var body: some View {
        BookingDetailView(
            reservation: context.reservation, tripName: context.trip.name,
            screenshots: store.documents.filter { $0.reservationID == context.reservation.id && $0.isImage },
            onEdit: onEdit,
            onDelete: {
                // Delete also clears the booking's itinerary entries, which needs the plan's rows.
                if !store.hasLoaded { await store.load() }
                guard store.hasLoaded else {
                    ActionErrors.shared.report("Couldn't delete the booking. The plan hadn't finished loading. Try again.")
                    return
                }
                await store.deleteReservation(context.reservation)
                onDeleted()
            },
            onOpenTrip: onOpenTrip)
        .task { if !store.hasLoaded { await store.load() } }
    }
}

// MARK: - Do next

/// "Do next": the open to-dos across her upcoming plans, soonest due first, tickable here.
/// Each row is ONE Button (tick); the plan is reached from the "Open plan" context action.
struct HomeDoNextCard: View {
    let doNext: HomeDoNext
    let ticking: Set<UUID>
    let tick: (HomeDoNextItem) -> Void
    let openPlan: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(kind: .itinerary, title: "Do next",
                          meta: doNext.totalOpen > 0 ? "\(doNext.totalOpen)" : nil)
            VStack(spacing: 0) {
                ForEach(doNext.items) { item in
                    row(item)
                    if item.id != doNext.items.last?.id { Divider() }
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
        Button { tick(item) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s + 4) {
                Image(systemName: ticking.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(Theme.Colors.brand).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.todo.title).font(.body.weight(.semibold)).foregroundStyle(FamilyPalette.ink)
                        .multilineTextAlignment(.leading)
                    Text(subtitle(item)).font(.subheadline)
                        .foregroundStyle(item.isOverdue ? Color.red : Color.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(ticking.contains(item.id))
        .contextMenu {
            Button { tick(item) } label: { Label("Mark done", systemImage: "checkmark.circle") }
            Button { openPlan(item.tripID) } label: { Label("Open plan", systemImage: "airplane") }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.todo.title), \(subtitle(item))")
        .accessibilityHint("Marks this to-do done")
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

    var body: some View {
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
                                KindIconTile(.booking, symbol: r.type.systemImage)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.title.isEmpty ? r.type.label : r.title)
                                        .font(.body.weight(.semibold)).foregroundStyle(FamilyPalette.ink)
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                    if let at = r.startAt {
                                        Text(at.formatted(.dateTime.hour().minute()))
                                            .font(.subheadline).foregroundStyle(.secondary)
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
