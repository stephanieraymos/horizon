import SwiftUI
import AppShellKit
import SupabaseSessionKit

/// All of Horizon for a family member who isn't an admin (a child): the packing lists of the trips they
/// are on. They see every item and tick only their own. No tabs, money, bookings, adding or editing.
struct MyPackingView: View {
    @Environment(MyPackingStore.self) private var store
    @Environment(AuthSession.self) private var auth
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmingSignOut: Bool?

    var body: some View {
        NavigationStack {
            root
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right") { confirmingSignOut = true }
                        } label: { Label("Account", systemImage: "person.crop.circle") }
                    }
                }
                .navigationDestination(for: UUID.self) { MyPackingListView(tripID: $0) }
        }
        .task { await store.loadTrips() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.loadTrips(joining: false) } }
        }
        .confirmDelete(item: $confirmingSignOut, title: { _ in "Sign out of Horizon?" },
                       message: { _ in "You'll need to sign in again to see your packing list." },
                       confirmLabel: "Sign Out", action: { _ in Task { await auth.signOut() } })
    }

    @ViewBuilder private var root: some View {
        // With one trip there is nothing to choose: its list is the first screen.
        if store.trips.count == 1, let only = store.trips.first {
            MyPackingListView(tripID: only.id)
        } else {
            ScrollView {
                VStack(spacing: Theme.Spacing.m) {
                    if !store.hasLoaded, let failure = store.failure {
                        LoadStateView(state: .failed(failure), retry: { Task { await store.loadTrips(joining: false) } },
                                      empty: { EmptyView() }, content: { EmptyView() })
                    } else if !store.hasLoaded {
                        SkeletonCards(count: 2).redacted(reason: .placeholder).accessibilityLabel("Loading")
                    } else if store.trips.isEmpty {
                        EmptyStateCard(kind: .packing, title: "Nothing to pack yet",
                                       message: "When you're going on a trip, your packing list shows up here.") { EmptyView() }
                    } else {
                        ForEach(store.trips) { trip in
                            NavigationLink(value: trip.id) { TripCard(trip: trip) }.buttonStyle(.plain)
                        }
                    }
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: 672)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.Colors.background)
            .refreshable { await store.loadTrips(joining: false) }
            .navigationTitle("Packing")
        }
    }

    private struct TripCard: View {
        let trip: MyPackingTrip

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                if trip.coverPhotoURL?.nilIfBlank != nil {
                    CoverImage(cover: trip.coverPhotoURL, focus: UnitPoint(x: trip.coverFocusX, y: trip.coverFocusY)) {
                        DataKind.packing.tint
                    }
                    .frame(height: 140)
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Text(trip.name).font(.title3.weight(.semibold)).foregroundStyle(FamilyPalette.ink)
                        .multilineTextAlignment(.leading)
                    if trip.departDate != nil {
                        Text(TripFormat.dateRange(trip.departDate, trip.returnDate)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    MyPackingProgress(packed: trip.minePacked, total: trip.mineTotal)
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .horizonCard()
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }
}

/// "3 of 8 of yours packed" with a bar; a plain line when none of the items are theirs.
private struct MyPackingProgress: View {
    let packed: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(total == 0 ? "Nothing on your list" : packed == total ? "All your things are packed" : "\(packed) of \(total) of yours packed")
                .font(.headline).foregroundStyle(FamilyPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if total > 0 {
                HorizonProgressBar(kind: .packing, fraction: Double(packed) / Double(total)).accessibilityHidden(true)
            }
        }
    }
}

/// One trip's list. Their items have a checkbox; everyone else's show their state only.
private struct MyPackingListView: View {
    let tripID: UUID
    @Environment(MyPackingStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 0

    private var trip: MyPackingTrip? { store.trips.first { $0.id == tripID } }
    private var sections: [MyPackingSection]? { store.itemsByTrip[tripID].map(MyPackingSection.build) }
    /// Theirs beside the others where there is room (iPad, the unfolded Duo).
    private var twoColumns: Bool { width > 640 && !typeSize.isAccessibilitySize }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                header
                if let sections {
                    if sections.isEmpty {
                        EmptyStateCard(kind: .packing, title: "Nothing to pack yet") { EmptyView() }
                    } else if twoColumns, sections.count > 1 {
                        HStack(alignment: .top, spacing: Theme.Spacing.m) {
                            column(Array(sections.prefix(1)))
                            column(Array(sections.dropFirst()))
                        }
                    } else {
                        column(sections)
                    }
                } else if let failure = store.failure {
                    LoadStateView(state: .failed(failure), retry: { Task { await store.loadItems(tripID, joining: false) } },
                                  empty: { EmptyView() }, content: { EmptyView() })
                } else {
                    SkeletonCards(count: 2).redacted(reason: .placeholder).accessibilityLabel("Loading")
                }
            }
            .padding(Theme.Spacing.m)
            .frame(maxWidth: twoColumns ? 1120 : 672)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Theme.Colors.background)
        .navigationTitle(trip?.name ?? "Packing")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.loadItems(tripID) }
        .refreshable {
            await store.loadTrips(joining: false)
            await store.loadItems(tripID, joining: false)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.loadItems(tripID, joining: false) } }
        }
    }

    @ViewBuilder private var header: some View {
        if let trip {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                if trip.departDate != nil {
                    Text(TripFormat.dateRange(trip.departDate, trip.returnDate)).font(.subheadline).foregroundStyle(.secondary)
                }
                MyPackingProgress(packed: trip.minePacked, total: trip.mineTotal)
            }
            .padding(Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .horizonCard()
            .accessibilityElement(children: .combine)
        }
    }

    private func column(_ sections: [MyPackingSection]) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    title(section)
                    ForEach(section.items) { row($0) }
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .horizonCard()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func title(_ section: MyPackingSection) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            switch section.kind {
            case .mine:
                Text("Yours")
            case .shared:
                Image(systemName: "person.2").foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Shared · packed once")
            case .person(let name, let avatar):
                PersonAvatar(name: name, avatarURL: avatar, size: 24).accessibilityHidden(true)
                Text(name)
            }
        }
        .font(.headline)
        .foregroundStyle(FamilyPalette.ink)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ item: MyPackingItem) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            if item.isMine {
                KindCheckbox(kind: .packing, isOn: item.checked, label: item.item,
                             onValue: "Packed", offValue: "Not packed") {
                    Task { await store.toggle(item, in: tripID) }
                }
                .disabled(store.pending[item.id] != nil)
            } else {
                // State only: not a button, and quieter than their own checkboxes.
                Image(systemName: item.checked ? "checkmark" : "minus")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(item.checked ? DataKind.packing.color : .secondary)
                    .frame(minWidth: 44, minHeight: 32)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                PackingName(name: item.item, quantity: item.quantity, done: item.checked)
                if let category = item.category?.nilIfBlank {
                    Text(category).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The checkbox already says its own item.
            .accessibilityElement(children: .combine)
            .accessibilityValue(item.isMine ? "" : item.checked ? "Packed" : "Not packed")
            if let icon = item.icon?.nilIfBlank, !typeSize.isAccessibilitySize {
                Image(systemName: icon).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
    }
}

/// Signed in, but the account's role isn't known yet: a spinner, or a retry when it can't be read.
/// The full app is never shown in the meantime.
struct ResolvingAccessView: View {
    let failed: Bool
    let retry: () async -> Void
    @Environment(AuthSession.self) private var auth
    @Environment(\.scenePhase) private var scenePhase
    @State private var retrying = false

    var body: some View {
        if failed {
            ContentUnavailableView {
                Label("Couldn't open Horizon", systemImage: "wifi.slash")
            } description: {
                Text("You're still signed in. Check your connection and try again.")
            } actions: {
                Button("Try Again") { run() }
                    .buttonStyle(HorizonPrimaryButtonStyle())
                    .disabled(retrying)
                Button("Sign Out") { Task { await auth.signOut() } }
            }
            .onChange(of: scenePhase) { _, phase in if phase == .active { run() } }
        } else {
            ProgressView()
        }
    }

    private func run() {
        guard !retrying else { return }
        retrying = true
        Task { await retry(); retrying = false }
    }
}
