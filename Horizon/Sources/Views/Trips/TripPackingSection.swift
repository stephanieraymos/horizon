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
    @State private var deleting: PackingDeleteTarget?
    @State private var showingTicks: FamilyMember?
    /// "Each packs their own" on the tidy card: the editor, filled in from the separate rows.
    @State private var spreading: MergeCandidate?
    @State private var confirmingMerge: MergeCandidate?
    @State private var tidying = false
    // Per-trip, on this device: "Not now" on the template offer.
    @AppStorage private var templateOfferDismissed: Bool
    // "Keep as is" names and "Not now" people, one per line.
    @AppStorage private var keptNames: String
    @AppStorage private var skippedTravelers: String

    /// Rows shown in the tab before "Open packing list" is the way to the rest.
    private static let rowLimit = 12

    init(store: TripDetailStore, trip: Trip) {
        self.store = store
        self.trip = trip
        _templateOfferDismissed = AppStorage(wrappedValue: false,
                                             "packing.templateOfferDismissed.\(store.tripID.uuidString)")
        _keptNames = AppStorage(wrappedValue: "", "packing.keptSeparate.\(store.tripID.uuidString)")
        _skippedTravelers = AppStorage(wrappedValue: "", "packing.skippedTravelers.\(store.tripID.uuidString)")
    }

    private var counts: PackingModel.Counts { PackingModel.counts(store.packing) }
    private var travelers: [FamilyMember] { PackingModel.travelers(of: trip, among: family.members) }

    private var scopes: [PackingModel.Scope] {
        PackingModel.scopes(items: store.packing, travelers: travelers.map { (id: $0.id, name: $0.name) })
    }

    private func label(for scope: PackingModel.Scope) -> String {
        switch scope {
        case .all: "All"
        case .shared: PackingModel.shared
        case .person(let id): family.memberName(id: id).map(PackingModel.firstName) ?? "Someone"
        }
    }

    private var rows: PackingModel.TabRows {
        PackingModel.tabRows(items: store.packing, scope: effectiveScope, limit: Self.rowLimit)
    }

    /// A chip whose person has no items any more falls back to All.
    private var effectiveScope: PackingModel.Scope { scopes.contains(scope) ? scope : .all }

    /// The next name typed separately on several lists, until she settles it. Not on a finished trip.
    private var tidyCandidate: MergeCandidate? {
        guard !trip.isPast else { return nil }
        let kept = Set(keptNames.split(separator: "\n").map(String.init))
        return PackingModel.mergeCandidates(store.packing).first { !kept.contains($0.id) }
    }

    /// Someone on the trip who is on none of its Each person lines.
    private var newTraveler: FamilyMember? {
        guard !trip.isPast else { return nil }
        let skipped = Set(skippedTravelers.split(separator: "\n").map(String.init))
        let strict = PackingModel.strictTravelers(of: trip, among: family.members)
        let missing = PackingModel.newTravellers(items: store.packing, travelers: strict.map(\.id))
        return strict.first { missing.contains($0.id) && !skipped.contains($0.id.uuidString) }
    }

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
                ForEach(PackingModel.childTicks(items: store.packing, members: family.members)) { ticksCard($0) }
                if let tidyCandidate { tidyCard(tidyCandidate) }
                if let newTraveler { newTravelerCard(newTraveler) }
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
            PackingItemEditView(store: store, trip: trip, existing: nil, defaultPerson: addDefaultPerson)
        }
        .foldSafeSheet(item: $editingItem) { item in
            PackingItemEditView(store: store, trip: trip, existing: item)
        }
        .foldSafeSheet(item: $spreading) { candidate in
            PackingItemEditView(store: store, trip: trip, existing: nil, merging: candidate)
        }
        .foldSafeSheet(item: $showingTicks) { ChildTicksView(store: store, child: $0) }
        .foldSafeSheet(isPresented: $showApplyTemplate) {
            ApplyTemplateSheet(store: store, travelerNames: trip.travelers ?? [])
        }
        .foldSafeSheet(isPresented: $showSaveTemplate) {
            SaveAsTemplateSheet(packing: store.packing)
        }
        .confirmPackingDelete($deleting, store: store, members: family.members)
        .confirmDelete(item: $confirmingMerge, title: { "Make \($0.name) one Shared item?" },
                       message: { "This removes \($0.items.count - 1) of the \($0.items.count) copies. It stays packed if any copy was." },
                       confirmLabel: "Make it Shared") { candidate in
            tidying = true
            Task {
                await store.setPackingLine(ids: candidate.items.map(\.id), item: candidate.name, category: candidate.category,
                                           quantity: candidate.quantity, for: .shared)
                tidying = false
            }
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
                    if let title = group.title {
                        Text(title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, Theme.Spacing.s)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(group.lines) { row($0) }
                }
                if shown.hidden > 0 {
                    Text("\(shown.hidden) more to pack in the full list")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.top, Theme.Spacing.xs)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ line: PackLine) -> some View {
        let item = line.items[0]
        let wholeLine = effectiveScope == .all && line.kind == .each
        Group {
            if wholeLine {
                PackLineRow(line: line, subtitle: line.category, members: family.members,
                            onToggle: { copy in Task { await store.togglePacking(copy) } },
                            onTap: { editingItem = item })
            } else {
                PackingRow(item: item, icon: trips.icon(forCategory: item.category), subtitle: subtitle(for: line),
                           onToggle: { Task { await store.togglePacking(item) } },
                           onTap: { editingItem = item })
            }
        }
        .contextMenu {
            Button("Edit", systemImage: "pencil") { editingItem = item }
            Button("Delete", systemImage: "trash", role: .destructive) {
                deleting = PackingDeleteTarget(item, in: store.packing, onOneList: !wholeLine)
            }
        }
    }

    /// "Dev · Health" for one person's item among everyone's; the category alone elsewhere.
    private func subtitle(for line: PackLine) -> String? {
        guard effectiveScope == .all, case .one(let id) = line.kind else { return line.category }
        return [label(for: .person(id)), line.category].compactMap { $0 }.joined(separator: " · ")
    }

    private func ticksCard(_ ticks: ChildTicks) -> some View {
        Button { showingTicks = ticks.child } label: {
            HStack(spacing: Theme.Spacing.s) {
                ChildTickMark(child: ticks.child).accessibilityHidden(true)
                Text("\(PackingModel.firstName(ticks.child.name)) ticked \(ticks.items.count)")
                    .font(.body.weight(.semibold)).foregroundStyle(FamilyPalette.ink)
                Spacer(minLength: Theme.Spacing.s)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, Theme.Spacing.m).padding(.vertical, Theme.Spacing.s)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(DataKind.packing.tint, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows what they ticked")
    }

    private func tidyCard(_ candidate: MergeCandidate) -> some View {
        PackingPrompt(text: "\(candidate.name) is on \(candidate.lists) lists", icon: "rectangle.stack") {
            Button("Make it Shared") { confirmingMerge = candidate }.buttonStyle(HorizonPrimaryButtonStyle())
            Button("Each packs their own") { spreading = candidate }
                .buttonStyle(.bordered).tint(DataKind.packing.color).frame(minHeight: 44)
            Button("Keep as is") { keptNames += candidate.id + "\n" }
                .buttonStyle(.bordered).tint(.secondary).frame(minHeight: 44)
        }
        .disabled(tidying)
    }

    private func newTravelerCard(_ person: FamilyMember) -> some View {
        let name = PackingModel.firstName(person.name)
        let count = PackingModel.joiningRows(person.id, in: store.packing, tripID: store.tripID).count
        return PackingPrompt(text: "\(name) has none of the items each person packs", icon: "person.badge.plus") {
            Button("Add \(name) to \(count) item\(count == 1 ? "" : "s")") {
                tidying = true
                Task { await store.addToEachLines(person.id); tidying = false }
            }
            .buttonStyle(HorizonPrimaryButtonStyle())
            Button("Not now") { skippedTravelers += person.id.uuidString + "\n" }
                .buttonStyle(.bordered).tint(.secondary).frame(minHeight: 44)
        }
        .disabled(tidying)
    }

    private var templateOffer: some View {
        PackingPrompt(text: "Everything is packed. Save this list as a template?", icon: "square.and.arrow.down") {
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
}

/// A suggestion on the Packing card: one line and its buttons, which wrap at large text.
private struct PackingPrompt<Actions: View>: View {
    let text: String
    let icon: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Label(text, systemImage: icon)
                .font(.callout).foregroundStyle(FamilyPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: Theme.Spacing.s) { actions() }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DataKind.packing.tint, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
    }
}
