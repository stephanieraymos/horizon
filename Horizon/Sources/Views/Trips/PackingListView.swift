import SwiftUI
import AppShellKit

/// Seed for a quick-add — pre-fills the new item's person and/or category (from
/// a group header or the active filters).
private struct PackingAddContext: Identifiable {
    let id = UUID()
    var person: UUID?
    var category: String?
}

/// A secondary bucket inside a primary group (e.g. "Bathroom" under a person).
/// `title == nil` means sub-grouping is off — just a flat list of items.
private struct PackSubGroup: Identifiable {
    // Stable identity so ForEach diffs by title, not a per-render UUID.
    var id: String { title ?? "" }
    let title: String?
    let icon: String?
    let items: [PackingItem]
}

private struct PackPrimaryGroup: Identifiable {
    var id: String { title }
    let title: String
    let icon: String
    let subgroups: [PackSubGroup]
    var allItems: [PackingItem] { subgroups.flatMap(\.items) }
}

/// Full-page packing list: filter by person and category, grouped, with per-item
/// editing (each item is assigned to a traveler on the trip).
struct PackingListView: View {
    let store: TripDetailStore
    let trip: Trip
    @Environment(FamilyStore.self) private var family
    @Environment(TripsStore.self) private var trips

    @State private var grouping: Grouping = .person
    @State private var subGroupOn = true
    @State private var personFilter: UUID?
    @State private var categoryFilter: String?
    @State private var editingItem: PackingItem?
    @State private var addContext: PackingAddContext?
    @State private var showApplyTemplate = false
    @State private var showSaveTemplate = false
    @State private var showManageCategories = false
    @State private var dropTargetTitle: String?
    @State private var deletingItem: PackingItem?
    // Per-trip: the bottom "Packed" section starts collapsed but remembers if you
    // expand it.
    @AppStorage private var packedExpanded: Bool

    init(store: TripDetailStore, trip: Trip) {
        self.store = store
        self.trip = trip
        _packedExpanded = AppStorage(wrappedValue: false,
                                     "packing.packedExpanded.\(store.tripID.uuidString)")
    }

    enum Grouping: String, CaseIterable { case person = "Person", category = "Category" }

    /// Reassign dragged items to a primary group — sets the person (Person
    /// grouping) or category (Category grouping) to match the drop target.
    private func moveItems(_ ids: [String], toPrimary group: PackPrimaryGroup) async {
        let targetPerson = group.allItems.first?.memberID
        for id in ids {
            guard let item = store.packing.first(where: { $0.id.uuidString == id }) else { continue }
            var updated = item
            if grouping == .person {
                guard updated.memberID != targetPerson else { continue }
                updated.memberID = targetPerson
            } else {
                let target = group.title == "Other" ? nil : group.title
                guard (updated.category?.nilIfBlank ?? "Other") != group.title else { continue }
                updated.category = target
            }
            await store.savePacking(updated)
        }
    }

    /// Categories offered by the "Move to category" menu — every managed category
    /// plus any already in use, with "Other" available as the catch-all.
    private var categoryMoveChoices: [String] {
        var seen = Set<String>(); var out: [String] = []
        for c in trips.packingCategories.map(\.name) + categoriesPresent + ["Other"]
        where seen.insert(c.lowercased()).inserted { out.append(c) }
        return out.sorted { subGroupBefore($0, $1) }
    }

    private func setCategory(_ item: PackingItem, _ c: String) async {
        var u = item; u.category = (c == "Other") ? nil : c
        await store.savePacking(u)
    }

    private func setPerson(_ item: PackingItem, _ id: UUID?) async {
        var u = item; u.memberID = id
        await store.savePacking(u)
    }

    /// Drop an item's card directly onto another item — it adopts that item's
    /// bucket(s). This makes the whole sub-group a drop target, since the thin
    /// sub-header alone is fiddly to hit.
    private func moveItems(_ ids: [String], ontoItemLike target: PackingItem) async {
        for id in ids where id != target.id.uuidString {
            guard let item = store.packing.first(where: { $0.id.uuidString == id }) else { continue }
            var updated = item
            if grouping == .person {
                updated.memberID = target.memberID
                if activeSub != nil { updated.category = target.category }
            } else {
                updated.category = target.category
                if activeSub != nil { updated.memberID = target.memberID }
            }
            // Skip a no-op drop (onto a sibling already in the same bucket).
            guard updated.memberID != item.memberID || updated.category != item.category else { continue }
            await store.savePacking(updated)
        }
    }

    /// Drop onto a sub-header — place the item in BOTH the primary group and the
    /// sub-group it was dropped into (person + category).
    private func moveItems(_ ids: [String], into group: PackPrimaryGroup, sub: PackSubGroup) async {
        let primaryPerson = group.allItems.first?.memberID
        let subPerson = sub.items.first?.memberID
        for id in ids {
            guard let item = store.packing.first(where: { $0.id.uuidString == id }) else { continue }
            var updated = item
            if grouping == .person {
                updated.memberID = primaryPerson
                updated.category = (sub.title == "Other") ? nil : sub.title
            } else {
                updated.category = (group.title == "Other") ? nil : group.title
                updated.memberID = subPerson
            }
            await store.savePacking(updated)
        }
    }

    /// Members on this trip (fallback: whole family).
    private var travelerMembers: [FamilyMember] {
        PackingModel.travelers(of: trip, among: family.members)
    }

    /// People who actually have items (for the filter chips).
    private var peopleWithItems: [FamilyMember] {
        let ids = Set(store.packing.compactMap(\.memberID))
        return travelerMembers.filter { ids.contains($0.id) }
    }
    /// Whether any item is shared (no person).
    private var hasSharedItems: Bool { store.packing.contains { $0.memberID == nil } }
    private var categoriesPresent: [String] {
        var seen = Set<String>(); var out: [String] = []
        for p in store.packing {
            let c = p.category?.nilIfBlank ?? "Other"
            if !seen.contains(c.lowercased()) { seen.insert(c.lowercased()); out.append(c) }
        }
        return out.sorted()
    }

    private var filtered: [PackingItem] {
        store.packing.filter { item in
            (personFilter == nil || item.memberID == personFilter) &&
            (categoryFilter == nil || (item.category?.nilIfBlank ?? "Other").caseInsensitiveCompare(categoryFilter!) == .orderedSame)
        }
    }

    private var progress: PackingModel.Counts { PackingModel.counts(filtered) }

    /// Still-to-pack items (drive the normal grouped list).
    private var unpackedItems: [PackingItem] { filtered.filter { !$0.checked } }
    /// Packed items (collected in the collapsed bottom section).
    private var packedItems: [PackingItem] { filtered.filter(\.checked) }

    /// The "other" dimension used to sort within the Packed sub-groups.
    private var otherDimension: Grouping { grouping == .person ? .category : .person }

    /// Packed items grouped by the primary group-by, each sub-group's items sorted
    /// by the other dimension, then alphabetically.
    private var packedGroups: [(title: String, items: [PackingItem])] {
        Dictionary(grouping: packedItems, by: { title(for: grouping, item: $0) })
            .map { (title: $0.key, items: $0.value.sorted { a, b in
                let ta = title(for: otherDimension, item: a)
                let tb = title(for: otherDimension, item: b)
                if ta.caseInsensitiveCompare(tb) != .orderedSame {
                    return ta.localizedCaseInsensitiveCompare(tb) == .orderedAscending
                }
                return a.item.localizedCaseInsensitiveCompare(b.item) == .orderedAscending
            }) }
            .sorted { subGroupBefore($0.title, $1.title) }
    }

    var body: some View {
        List {
            if let notice = store.packingTaskNotice {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                        Text(notice).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            store.packingTaskNotice = nil
                        } label: {
                            Image(systemName: "xmark").font(.footnote)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Dismiss")
                    }
                }
            }
            if store.packing.isEmpty {
                ContentUnavailableView {
                    Label("Nothing packed yet", systemImage: "bag")
                } description: {
                    Text("Add items per person, or apply a template.")
                } actions: {
                    Button("Add item") { addContext = PackingAddContext(person: nil, category: nil) }
                        .buttonStyle(HorizonPrimaryButtonStyle())
                    Button("Apply template") { showApplyTemplate = true }
                }
            } else {
                Section {
                    Picker("Group by", selection: $grouping) {
                        ForEach(Grouping.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    filterChips
                    HStack(spacing: Theme.Spacing.m) {
                        ProgressRing(kind: .packing, fraction: progress.fraction).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(progress.packed) of \(progress.total) packed").font(.subheadline.weight(.medium))
                            HorizonProgressBar(kind: .packing, fraction: progress.fraction).accessibilityHidden(true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                ForEach(primaryGroups) { group in
                    Section {
                        ForEach(group.subgroups) { sub in
                            if sub.title != nil { subHeader(sub, in: group, color: groupColor) }
                            ForEach(sub.items) { item in packingRow(item) }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Image(systemName: group.icon).font(.footnote)
                            Text(group.title).font(.subheadline.weight(.semibold))
                            Spacer()
                            Button {
                                addContext = PackingAddContext(
                                    person: grouping == .person ? group.allItems.first?.memberID : personFilter,
                                    category: grouping == .category ? group.allItems.first?.category : categoryFilter)
                            } label: {
                                Image(systemName: "plus.circle").font(.subheadline)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Add to \(group.title)")
                        }
                        .foregroundStyle(groupColor)
                        .textCase(nil)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                        .background(dropTargetTitle == group.title
                                    ? groupColor.opacity(0.18) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                        // Drop an item's card here to reassign it to this person /
                        // category (its member/category updates automatically).
                        .dropDestination(for: String.self) { ids, _ in
                            Task { await moveItems(ids, toPrimary: group) }
                            return true
                        } isTargeted: { dropTargetTitle = $0 ? group.title : nil }
                    }
                }
                packedSection
            }
        }
        .navigationTitle("Packing")
        #if !targetEnvironment(macCatalyst)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Then by", selection: $subGroupOn) {
                        Text("No sub-groups").tag(false)
                        Text("Sub-group by \(grouping == .person ? "category" : "person")").tag(true)
                    }
                    Divider()
                    Button("Add item", systemImage: "plus") {
                        addContext = PackingAddContext(person: personFilter, category: categoryFilter)
                    }
                    Button("Apply template", systemImage: "suitcase") { showApplyTemplate = true }
                    if !store.packing.isEmpty {
                        Button("Save list as template", systemImage: "square.and.arrow.down") { showSaveTemplate = true }
                    }
                    Button("Manage categories", systemImage: "tag") { showManageCategories = true }
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
        }
        // Above the shell when the plan is (`opensSheetsAboveShell`): a fold keeps the draft (horizon#9).
        .foldSafeSheet(item: $addContext) { ctx in
            PackingItemEditView(store: store, existing: nil, travelers: travelerMembers,
                                defaultPerson: ctx.person, defaultCategory: ctx.category)
        }
        .foldSafeSheet(item: $editingItem) { item in
            PackingItemEditView(store: store, existing: item, travelers: travelerMembers,
                                defaultPerson: nil, defaultCategory: nil)
        }
        .foldSafeSheet(isPresented: $showApplyTemplate) {
            ApplyTemplateSheet(store: store, travelerNames: trip.travelers ?? [])
        }
        .foldSafeSheet(isPresented: $showSaveTemplate) {
            SaveAsTemplateSheet(packing: store.packing)
        }
        .sheet(isPresented: $showManageCategories) { ManageCategoriesView(store: store) }
        .confirmDelete(item: $deletingItem, title: { "Delete \($0.item)?" }) { item in
            Task { await store.deletePacking(item) }
        }
    }

    // MARK: Filter chips

    private var filterChips: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !peopleWithItems.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        KindFilterChip(kind: .packing, label: "All", active: personFilter == nil) { personFilter = nil }
                        ForEach(peopleWithItems) { m in
                            KindFilterChip(kind: .packing, label: m.name.split(separator: " ").first.map(String.init) ?? m.name,
                                           active: personFilter == m.id) {
                                personFilter = (personFilter == m.id) ? nil : m.id
                            }
                        }
                    }
                }
            }
            if !categoriesPresent.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        KindFilterChip(kind: .packing, label: "All", active: categoryFilter == nil) { categoryFilter = nil }
                        ForEach(categoriesPresent, id: \.self) { c in
                            KindFilterChip(kind: .packing, label: c, active: categoryFilter?.caseInsensitiveCompare(c) == .orderedSame) {
                                categoryFilter = (categoryFilter?.caseInsensitiveCompare(c) == .orderedSame) ? nil : c
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Grouping

    /// Group headers wear the colour of what they group (colour means data, F1): people are the
    /// people kind, categories the packing kind. No per-title hashing.
    private var groupColor: Color { (grouping == .person ? DataKind.people : DataKind.packing).color }

    /// The active secondary dimension, or nil when sub-grouping is off (only two
    /// dimensions exist, so it's always "the other one").
    private var activeSub: Grouping? {
        guard subGroupOn else { return nil }
        return grouping == .person ? .category : .person
    }

    private func title(for dim: Grouping, item: PackingItem) -> String {
        switch dim {
        case .person: return item.memberID.flatMap { family.memberName(id: $0) } ?? "Everyone"
        case .category: return item.category?.nilIfBlank ?? "Other"
        }
    }

    private func icon(for dim: Grouping, title: String, items: [PackingItem]) -> String {
        switch dim {
        case .person: return items.first?.memberID == nil ? "person.2.circle" : "person.circle"
        case .category: return trips.icon(forCategory: title)
        }
    }

    /// Alphabetical, but the catch-all buckets ("Other" / "Everyone") sort last.
    private func subGroupBefore(_ a: String, _ b: String) -> Bool { PackingModel.groupBefore(a, b) }

    private var primaryGroups: [PackPrimaryGroup] {
        Dictionary(grouping: unpackedItems, by: { title(for: grouping, item: $0) })
            .map { pTitle, pItems -> PackPrimaryGroup in
                let subgroups: [PackSubGroup]
                if let sub = activeSub {
                    subgroups = Dictionary(grouping: pItems, by: { title(for: sub, item: $0) })
                        .map { sTitle, sItems in
                            PackSubGroup(title: sTitle,
                                         icon: icon(for: sub, title: sTitle, items: sItems),
                                         items: sItems.sorted { $0.item < $1.item })
                        }
                        .sorted { subGroupBefore($0.title ?? "", $1.title ?? "") }
                } else {
                    subgroups = [PackSubGroup(title: nil, icon: nil, items: pItems.sorted { $0.item < $1.item })]
                }
                return PackPrimaryGroup(title: pTitle,
                                        icon: icon(for: grouping, title: pTitle, items: pItems),
                                        subgroups: subgroups)
            }
            .sorted { subGroupBefore($0.title, $1.title) }
    }

    /// A single packing item row with all its interactions (toggle, tap-to-edit,
    /// drag + drop to regroup, long-press move menu, swipe-delete). Reused by the
    /// unpacked groups and the Packed section.
    @ViewBuilder
    private func packingRow(_ item: PackingItem) -> some View {
        PackingRow(item: item, icon: trips.icon(forCategory: item.category),
                   subtitle: activeSub == nil ? subtitle(for: item) : nil,
                   tapsViaCaller: true,
                   onToggle: { Task { await store.togglePacking(item) } },
                   onTap: { editingItem = item })
        .onTapGesture { editingItem = item }
        .draggable(item.id.uuidString)
        .dropDestination(for: String.self) { ids, _ in
            Task { await moveItems(ids, ontoItemLike: item) }
            return true
        }
        .contextMenu {
            Menu("Move to category") {
                ForEach(categoryMoveChoices, id: \.self) { c in
                    Button { Task { await setCategory(item, c) } } label: {
                        Label(c, systemImage: (item.category?.nilIfBlank ?? "Other") == c ? "checkmark" : trips.icon(forCategory: c))
                    }
                }
            }
            Menu("Move to person") {
                Button { Task { await setPerson(item, nil) } } label: {
                    Label("Everyone", systemImage: item.memberID == nil ? "checkmark" : "person.2")
                }
                ForEach(travelerMembers) { m in
                    Button { Task { await setPerson(item, m.id) } } label: {
                        Label(m.name, systemImage: item.memberID == m.id ? "checkmark" : "person")
                    }
                }
            }
            Button("Edit", systemImage: "pencil") { editingItem = item }
            Button("Delete", systemImage: "trash", role: .destructive) { deletingItem = item }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { deletingItem = item } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    /// The collapsed-by-default "Packed" section pinned at the bottom — checked
    /// items, sub-grouped by the primary group-by.
    @ViewBuilder
    private var packedSection: some View {
        if !packedItems.isEmpty {
            Section {
                if packedExpanded {
                    ForEach(packedGroups, id: \.title) { g in
                        packedSubHeader(g.title)
                        ForEach(g.items) { packingRow($0) }
                    }
                }
            } header: {
                Button { withAnimation(.snappy) { packedExpanded.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: packedExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                        Image(systemName: "checkmark.circle.fill").font(.footnote)
                        Text("Packed").font(.subheadline.weight(.semibold))
                        Text("· \(packedItems.count)").font(.caption).opacity(0.7)
                        Spacer()
                    }
                    .foregroundStyle(.secondary)
                    .textCase(nil)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Sub-heading inside the Packed section (tinted by the group's colour).
    private func packedSubHeader(_ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: grouping == .person ? "person.circle" : trips.icon(forCategory: title))
                .font(.caption2)
            Text(title).font(.caption.weight(.semibold)).textCase(.uppercase).kerning(0.4)
            Spacer()
        }
        .foregroundStyle(groupColor)
        .padding(.leading, 6).padding(.vertical, 2)
        .listRowSeparator(.hidden)
    }

    /// Small sub-heading row shown above each secondary bucket, tinted with its
    /// parent group's colour so it reads as a sub-section, not another item.
    private func subHeader(_ sub: PackSubGroup, in group: PackPrimaryGroup, color: Color) -> some View {
        let key = "\(group.title)|\(sub.title ?? "")"
        return HStack(spacing: 6) {
            if let icon = sub.icon { Image(systemName: icon).font(.caption2) }
            Text(sub.title ?? "").font(.caption.weight(.semibold))
                .textCase(.uppercase).kerning(0.4)
            Spacer()
            Button {
                addContext = PackingAddContext(person: sub.items.first?.memberID,
                                               category: sub.items.first?.category?.nilIfBlank)
            } label: {
                Image(systemName: "plus.circle").font(.caption)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add to \(sub.title ?? "")")
        }
        .foregroundStyle(color)
        .padding(.leading, 6)
        .padding(.vertical, 2)
        .background(dropTargetTitle == key ? color.opacity(0.18) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .listRowSeparator(.hidden)
        .contentShape(Rectangle())
        // Drop an item here to move it into this primary + sub-group.
        .dropDestination(for: String.self) { ids, _ in
            Task { await moveItems(ids, into: group, sub: sub) }
            return true
        } isTargeted: { dropTargetTitle = $0 ? key : nil }
    }

    /// Secondary label per row — the dimension not used for grouping (shown only
    /// when sub-grouping is off, since otherwise the sub-header covers it).
    private func subtitle(for item: PackingItem) -> String? {
        switch grouping {
        case .person: return item.category?.nilIfBlank
        case .category: return item.memberID.flatMap { family.memberName(id: $0) } ?? "Everyone"
        }
    }
}

/// One packing row, shared by the tab and the full list: the checkbox is its own Button. By default
/// the name is ONE plain Button (tap = edit). Where the row is also `.draggable` (the full list),
/// pass `tapsViaCaller: true`: a full-row Button swallows the long-press a drag needs (the
/// PurchaseRow fix, ebff25a), so the row body is plain and the caller adds `.onTapGesture`.
struct PackingRow: View {
    let item: PackingItem
    let icon: String
    var subtitle: String? = nil
    var tapsViaCaller = false
    let onToggle: () -> Void
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            KindCheckbox(kind: .packing, isOn: item.checked, label: item.item,
                         onValue: "Packed", offValue: "Not packed", action: onToggle)
            if tapsViaCaller {
                label
            } else {
                Button(action: onTap) { label }.buttonStyle(.plain)
            }
        }
    }

    private var label: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.item)
                    .strikethrough(item.checked)
                    .foregroundStyle(item.checked ? .secondary : FamilyPalette.ink)
                if let subtitle = subtitle?.nilIfBlank {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: icon).foregroundStyle(.secondary).font(.caption)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(tapsViaCaller ? .isButton : [])
    }
}

/// Add or edit a packing item; the person is chosen from the trip's travelers.
struct PackingItemEditView: View {
    let store: TripDetailStore
    let existing: PackingItem?
    let travelers: [FamilyMember]
    var defaultPerson: UUID?
    var defaultCategory: String?

    @Environment(FamilyStore.self) private var family
    @Environment(TripsStore.self) private var trips
    @Environment(\.dismiss) private var dismiss

    @State private var memberID: UUID?
    @State private var item = ""
    @State private var categoryText = ""
    @State private var pendingIcon = "shippingbox"
    @State private var showIconPicker = false
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("For", selection: $memberID) {
                    Text("Everyone").tag(UUID?.none)
                    ForEach(travelers) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                TextField("Item", text: $item)
                Section("Category") {
                    ComboField(
                        placeholder: "Search or add a category",
                        text: $categoryText,
                        options: trips.packingCategories.map { .init(id: $0.id.uuidString, name: $0.name, icon: $0.icon) },
                        onAdd: { _ in showIconPicker = true })
                }
            }
            .navigationTitle(existing == nil ? "Add Item" : "Edit Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .disabled(item.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
            .onAppear {
                if let e = existing {
                    memberID = e.memberID; item = e.item; categoryText = e.category ?? ""
                } else {
                    // Default to the active person filter, else "Everyone".
                    memberID = defaultPerson
                    categoryText = defaultCategory ?? ""
                }
            }
            .sheet(isPresented: $showIconPicker) {
                IconPicker(current: pendingIcon) { icon in
                    pendingIcon = icon
                    if let fid = family.familyID {
                        Task { await trips.createPackingCategory(familyID: fid, name: categoryText, icon: icon) }
                    }
                }
            }
        }
    }

    private func save() async {
        // memberID may be nil — that means "Everyone" (shared), which is valid.
        // Start from the existing row, so its quantity and its link to the other copies are kept.
        var updated = existing ?? PackingItem(tripID: store.tripID, memberID: memberID, item: "")
        updated.memberID = memberID
        updated.item = item.trimmingCharacters(in: .whitespaces)
        updated.category = categoryText.nilIfBlank
        // Stay open on failure: the store reported it through ActionErrors.
        // A failed save brings Save back (no stuck spinner); success dismisses.
        if await SaveFlow.run(setSaving: { isSaving = $0 }, { await store.savePacking(updated) }) { dismiss() }
    }
}

/// Manage packing categories — add, rename, change icon, or delete.
struct ManageCategoriesView: View {
    let store: TripDetailStore
    @Environment(TripsStore.self) private var trips
    @Environment(\.dismiss) private var dismiss
    @State private var editing: PackingCategoryItem?
    @State private var addingNew = false
    @State private var deletingCategory: PackingCategoryItem?

    var body: some View {
        NavigationStack {
            List {
                ForEach(trips.packingCategories) { cat in
                    Button { editing = cat } label: {
                        HStack(spacing: 12) {
                            Image(systemName: cat.icon)
                                .foregroundStyle(Theme.Colors.brand).frame(width: 28)
                            Text(cat.name).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "pencil").foregroundStyle(.secondary).font(.caption)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            deletingCategory = cat
                        } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            }
            .navigationTitle("Categories")
            #if !targetEnvironment(macCatalyst)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .primaryAction) {
                    Button("Add category", systemImage: "plus") { addingNew = true }
                }
            }
            .sheet(item: $editing) { cat in CategoryEditView(store: store, category: cat) }
            .sheet(isPresented: $addingNew) { CategoryEditView(store: store, category: nil) }
            .confirmDelete(item: $deletingCategory, title: { "Delete the \($0.name) category?" }) { cat in
                Task { await trips.deletePackingCategory(cat) }
            }
        }
    }
}

/// Add or edit a single packing category (name + icon).
private struct CategoryEditView: View {
    let store: TripDetailStore
    let category: PackingCategoryItem?
    @Environment(TripsStore.self) private var trips
    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var icon: String
    @State private var showIconPicker = false

    init(store: TripDetailStore, category: PackingCategoryItem?) {
        self.store = store
        self.category = category
        _name = State(initialValue: category?.name ?? "")
        _icon = State(initialValue: category?.icon ?? "shippingbox")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Category name", text: $name)
                    Button { showIconPicker = true } label: {
                        HStack {
                            Text("Icon").foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: icon).foregroundStyle(Theme.Colors.brand)
                        }
                    }
                }
            }
            .navigationTitle(category == nil ? "New Category" : "Edit Category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") { Task { await save() } }.horizonToolbarLabel()
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .sheet(isPresented: $showIconPicker) {
                IconPicker(current: icon) { icon = $0 }
            }
        }
    }

    private func save() async {
        guard let fid = family.familyID else { return }
        // Stay open on failure: the store reported it through ActionErrors.
        if let category {
            guard await trips.updatePackingCategory(category, name: name, icon: icon) else { return }
            // Reload so the current trip's items reflect a renamed category; a
            // post-write reload must not join a load that started before the write.
            await store.load(joining: false)
        } else {
            guard await trips.createPackingCategory(familyID: fid, name: name, icon: icon) != nil else { return }
        }
        dismiss()
    }
}
