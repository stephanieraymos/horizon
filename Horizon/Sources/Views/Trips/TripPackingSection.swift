import SwiftUI
import AppShellKit

/// The Packing card on the Packing and to-dos tab: progress, whose list, the next rows to pack
/// (tickable here), and one push to the full list (group by, filters, drag, templates, categories).
struct TripPackingSection: View {
    let store: TripDetailStore
    let trip: Trip
    @Environment(FamilyStore.self) private var family
    @Environment(TripsStore.self) private var trips

    @State private var scope: PackingModel.Scope = .all
    @State private var showAdd = false
    @State private var showApplyTemplate = false
    @State private var showSaveTemplate = false
    @State private var editingItem: PackingItem?
    @State private var deleting: PackingItem?
    // Per-trip, on this device: "Not now" on the template offer.
    @AppStorage private var templateOfferDismissed: Bool

    /// Rows shown in the tab before "Open packing list" is the way to the rest.
    private static let rowLimit = 12

    init(store: TripDetailStore, trip: Trip) {
        self.store = store
        self.trip = trip
        _templateOfferDismissed = AppStorage(wrappedValue: false,
                                             "packing.templateOfferDismissed.\(store.tripID.uuidString)")
    }

    private var counts: PackingModel.Counts { PackingModel.counts(store.packing) }
    private var travelers: [FamilyMember] { PackingModel.travelers(of: trip, among: family.members) }

    private var scopes: [PackingModel.Scope] {
        PackingModel.scopes(items: store.packing, travelers: travelers.map { (id: $0.id, name: $0.name) })
    }

    private func label(for scope: PackingModel.Scope) -> String {
        switch scope {
        case .all: "All"
        case .everyone: PackingModel.everyone
        case .person(let id):
            family.memberName(id: id).map { $0.split(separator: " ").first.map(String.init) ?? $0 } ?? "Someone"
        }
    }

    private var rows: PackingModel.TabRows {
        PackingModel.tabRows(items: store.packing, scope: effectiveScope,
                             name: { family.memberName(id: $0) }, limit: Self.rowLimit)
    }

    /// A chip whose person has no items any more falls back to All.
    private var effectiveScope: PackingModel.Scope { scopes.contains(scope) ? scope : .all }

    private var addDefaultPerson: UUID? {
        if case .person(let id) = effectiveScope { return id }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeader(kind: .packing, title: "Packing",
                          meta: counts.total == 0 ? nil : "\(counts.packed) of \(counts.total) packed",
                          add: { showAdd = true })

            if counts.total == 0 {
                emptyState
            } else {
                progress
                if scopes.count > 2 { chips }
                packingRows
                if PackingModel.offersTemplate(counts, dismissed: templateOfferDismissed) { templateOffer }
            }

            NavigationLink {
                PackingListView(store: store, trip: trip)
            } label: {
                HStack {
                    Text("Open packing list").font(.body.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .foregroundStyle(DataKind.packing.color)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
        .foldSafeSheet(isPresented: $showAdd) {
            PackingItemEditView(store: store, existing: nil, travelers: travelers,
                                defaultPerson: addDefaultPerson, defaultCategory: nil)
        }
        .foldSafeSheet(item: $editingItem) { item in
            PackingItemEditView(store: store, existing: item, travelers: travelers,
                                defaultPerson: nil, defaultCategory: nil)
        }
        .foldSafeSheet(isPresented: $showApplyTemplate) {
            ApplyTemplateSheet(store: store, travelerNames: trip.travelers ?? [])
        }
        .foldSafeSheet(isPresented: $showSaveTemplate) {
            SaveAsTemplateSheet(packing: store.packing)
        }
        .confirmDelete(item: $deleting, title: { "Delete \($0.item)?" }) { item in
            Task { await store.deletePacking(item) }
        }
    }

    // MARK: Pieces

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Nothing packed yet. Add items or apply a template.")
                .font(.callout).foregroundStyle(.secondary)
            FlowLayout(spacing: Theme.Spacing.s) {
                Button("Add item") { showAdd = true }
                    .buttonStyle(HorizonPrimaryButtonStyle())
                Button("Apply template") { showApplyTemplate = true }
                    .buttonStyle(.bordered).tint(DataKind.packing.color)
                    .frame(minHeight: 44)
            }
        }
    }

    private var progress: some View {
        HStack(spacing: Theme.Spacing.m) {
            ProgressRing(kind: .packing, fraction: counts.fraction).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("\(counts.packed) of \(counts.total) packed").font(.headline)
                HorizonProgressBar(kind: .packing, fraction: counts.fraction).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var chips: some View {
        FlowLayout(spacing: Theme.Spacing.s) {
            ForEach(scopes, id: \.self) { s in
                KindFilterChip(kind: .packing, label: label(for: s), active: effectiveScope == s) { scope = s }
            }
        }
    }

    @ViewBuilder
    private var packingRows: some View {
        let shown = rows
        if shown.groups.isEmpty {
            Label("Everything here is packed", systemImage: "checkmark.circle.fill")
                .font(.callout).foregroundStyle(DataKind.packing.color)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(shown.groups, id: \.title) { group in
                    if effectiveScope == .all && shown.groups.count > 1 {
                        Text(group.title)
                            .font(.footnote.weight(.semibold)).textCase(.uppercase)
                            .foregroundStyle(DataKind.people.color)
                            .padding(.top, Theme.Spacing.s)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(group.items) { item in
                        PackingRow(item: item, icon: trips.icon(forCategory: item.category),
                                   subtitle: item.category,
                                   onToggle: { Task { await store.togglePacking(item) } },
                                   onTap: { editingItem = item })
                            .contextMenu {
                                Button("Edit", systemImage: "pencil") { editingItem = item }
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = item }
                            }
                    }
                }
                if shown.hidden > 0 {
                    Text("\(shown.hidden) more to pack in the full list")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.top, Theme.Spacing.xs)
                }
            }
        }
    }

    private var templateOffer: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Label("Everything is packed. Save this list as a template?", systemImage: "square.and.arrow.down")
                .font(.callout).foregroundStyle(FamilyPalette.ink)
            HStack(spacing: Theme.Spacing.s) {
                Button("Save as template") {
                    templateOfferDismissed = true
                    showSaveTemplate = true
                }
                .buttonStyle(HorizonPrimaryButtonStyle())
                Button("Not now") { templateOfferDismissed = true }
                    .buttonStyle(.bordered).tint(.secondary)
                    .frame(minHeight: 44)
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DataKind.packing.tint, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
    }
}
