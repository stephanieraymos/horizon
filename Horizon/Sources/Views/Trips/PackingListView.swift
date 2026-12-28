import SwiftUI
import AppShellKit

/// Seed for a quick-add — pre-fills the new item's person and/or category (from
/// a group header or the active filters).
private struct PackingAddContext: Identifiable {
    let id = UUID()
    var person: UUID?
    var category: String?
    var each = false
}

/// A secondary bucket inside a primary group (e.g. "Bathroom" under a person).
/// `title == nil` means sub-grouping is off — just a flat list of items.
private struct PackSubGroup: Identifiable {
    // Stable identity so ForEach diffs by title, not a per-render UUID.
    var id: String { title ?? "" }
    let title: String?
    let icon: String?
    let lines: [PackLine]
}

private struct PackPrimaryGroup: Identifiable {
    var id: String { title }
    let title: String
    let icon: String
    let subgroups: [PackSubGroup]
    var lines: [PackLine] { subgroups.flatMap(\.lines) }
}

/// Full-page packing list: filter by person and category, grouped, with per-item
/// editing (an item is Shared, on each person's list, or one person's).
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
    @State private var deleting: PackingDeleteTarget?
    /// A copy of an Each person line she tried to hand to someone else.
    @State private var refusedMove: PackingItem?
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

    /// By category an Each person line is one row with a chip per person. By person, or filtered to one
    /// person, every copy is its own row with a normal checkbox.
    private var showsLines: Bool { grouping == .category && personFilter == nil }

    // MARK: Moves

    private func perform(_ move: PackingModel.Move, of item: PackingItem) async {
        switch move {
        case .none: break
        case .refused: refusedMove = item
        case .line(let ids, let category): await store.setLineCategory(ids: ids, to: category)
        case .row(let row): await store.savePacking(row)
        }
    }

    private func move(_ item: PackingItem, member: PackingModel.Change<UUID?> = .keep,
                      category: PackingModel.Change<String?> = .keep) async {
        await perform(PackingModel.move(item, member: member, category: category, in: store.packing), of: item)
    }

    private func dragged(_ ids: [String]) -> [PackingItem] {
        ids.compactMap { id in store.packing.first { $0.id.uuidString == id } }
    }

    /// The person a drop next to this row means. A whole Each person line stands for nobody in particular.
    private func member(of line: PackLine?) -> PackingModel.Change<UUID?> {
        guard let line, !(showsLines && line.kind == .each) else { return .keep }
        return .set(line.items[0].memberID)
    }

    private func category(titled title: String?) -> PackingModel.Change<String?> {
        .set(title == PackingModel.other ? nil : title)
    }

    /// Reassign dragged items to a primary group — sets the person (Person
    /// grouping) or category (Category grouping) to match the drop target.
    private func moveItems(_ ids: [String], toPrimary group: PackPrimaryGroup) async {
        for item in dragged(ids) {
            if grouping == .person { await move(item, member: member(of: group.lines.first)) }
            else { await move(item, category: category(titled: group.title)) }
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

    /// Drop an item's card directly onto another item — it adopts that item's
    /// bucket(s). This makes the whole sub-group a drop target, since the thin
    /// sub-header alone is fiddly to hit.
    private func moveItems(_ ids: [String], ontoItemLike target: PackLine) async {
        let sub = activeSub != nil
        for item in dragged(ids) where !target.items.contains(where: { $0.id == item.id }) {
            await move(item, member: grouping == .person || sub ? member(of: target) : .keep,
                       category: grouping == .category || sub ? .set(target.category) : .keep)
        }
    }

    /// Drop onto a sub-header — place the item in BOTH the primary group and the
    /// sub-group it was dropped into (person + category).
    private func moveItems(_ ids: [String], into group: PackPrimaryGroup, sub: PackSubGroup) async {
        for item in dragged(ids) {
            if grouping == .person {
                await move(item, member: member(of: group.lines.first), category: category(titled: sub.title))
            } else {
                await move(item, member: member(of: sub.lines.first), category: category(titled: group.title))
            }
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
    private var categoriesPresent: [String] {
        var seen = Set<String>(); var out: [String] = []
        for p in store.packing {
            let c = p.category?.nilIfBlank ?? "Other"
            if !seen.contains(c.lowercased()) { seen.insert(c.lowercased()); out.append(c) }
        }
        return out.sorted()
    }

    /// The rows: whole lines where `showsLines`, else one per item.
    private var filtered: [PackLine] {
        let items = store.packing.filter { personFilter == nil || $0.memberID == personFilter }
        let rows = showsLines ? PackingModel.lines(items) : items.compactMap { PackLine(id: $0.id, items: [$0]) }
        guard let categoryFilter else { return rows }
        return rows.filter { ($0.category ?? "Other").caseInsensitiveCompare(categoryFilter) == .orderedSame }
    }

    private var progress: PackingModel.Counts { PackingModel.counts(filtered.flatMap(\.items)) }

    /// Rows with something left to pack (drive the normal grouped list).
    private var unpackedRows: [PackLine] { filtered.filter { !$0.counts.isComplete } }
    /// Packed rows (collected in the collapsed bottom section).
    private var packedRows: [PackLine] { filtered.filter(\.counts.isComplete) }

    /// The "other" dimension used to sort within the Packed sub-groups.
    private var otherDimension: Grouping { grouping == .person ? .category : .person }

    /// Packed items grouped by the primary group-by, each sub-group's items sorted
    /// by the other dimension, then alphabetically.
    private var packedGroups: [(title: String, lines: [PackLine])] {
        Dictionary(grouping: packedRows, by: { title(for: grouping, line: $0) })
            .map { (title: $0.key, lines: $0.value.sorted { a, b in
                let ta = title(for: otherDimension, line: a)
                let tb = title(for: otherDimension, line: b)
                if ta.caseInsensitiveCompare(tb) != .orderedSame {
                    return ta.localizedCaseInsensitiveCompare(tb) == .orderedAscending
                }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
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
                    Text("Add items for the group or for each person, or apply a template.")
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
                            ForEach(sub.lines) { line in packingRow(line) }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Image(systemName: group.icon).font(.footnote)
                            Text(group.title).font(.subheadline.weight(.semibold))
                            Spacer()
                            Button {
                                addContext = PackingAddContext(
                                    person: grouping == .person ? group.lines.first?.items[0].memberID : personFilter,
                                    category: grouping == .category ? group.lines.first?.category : categoryFilter)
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
            PackingItemEditView(store: store, trip: trip, existing: nil, defaultPerson: ctx.person,
                                defaultCategory: ctx.category, defaultEach: ctx.each)
        }
        .foldSafeSheet(item: $editingItem) { item in
            PackingItemEditView(store: store, trip: trip, existing: item)
        }
        .foldSafeSheet(isPresented: $showApplyTemplate) {
            ApplyTemplateSheet(store: store, travelerNames: trip.travelers ?? [])
        }
        .foldSafeSheet(isPresented: $showSaveTemplate) {
            SaveAsTemplateSheet(packing: store.packing)
        }
        .sheet(isPresented: $showManageCategories) { ManageCategoriesView(store: store) }
        .confirmPackingDelete($deleting, store: store, members: family.members)
        .alert("\(refusedMove?.item ?? "") is on each person's list", isPresented: Binding(
            get: { refusedMove != nil }, set: { if !$0 { refusedMove = nil } }), presenting: refusedMove) { item in
            Button("Who packs it") { editingItem = item }
            Button("OK", role: .cancel) {}
        } message: { _ in
            Text("One person's copy can't move to someone else. Change who packs it instead.")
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

    private func title(for dim: Grouping, line: PackLine) -> String {
        switch dim {
        case .person:
            if showsLines, line.kind == .each { return PackingModel.eachPerson }
            return line.items[0].memberID.flatMap { family.memberName(id: $0) } ?? PackingModel.shared
        case .category: return line.category ?? "Other"
        }
    }

    private func icon(for dim: Grouping, title: String, lines: [PackLine]) -> String {
        switch dim {
        case .person: return [PackingModel.shared, PackingModel.eachPerson].contains(title) ? "person.2.circle" : "person.circle"
        case .category: return trips.icon(forCategory: title)
        }
    }

    /// Alphabetical, but the catch-all buckets ("Other" / "Shared") sort last.
    private func subGroupBefore(_ a: String, _ b: String) -> Bool { PackingModel.groupBefore(a, b) }

    private var primaryGroups: [PackPrimaryGroup] {
        Dictionary(grouping: unpackedRows, by: { title(for: grouping, line: $0) })
            .map { pTitle, pLines -> PackPrimaryGroup in
                let subgroups: [PackSubGroup]
                if let sub = activeSub {
                    subgroups = Dictionary(grouping: pLines, by: { title(for: sub, line: $0) })
                        .map { sTitle, sLines in
                            PackSubGroup(title: sTitle,
                                         icon: icon(for: sub, title: sTitle, lines: sLines),
                                         lines: sLines.sorted { $0.name < $1.name })
                        }
                        .sorted { subGroupBefore($0.title ?? "", $1.title ?? "") }
                } else {
                    subgroups = [PackSubGroup(title: nil, icon: nil, lines: pLines.sorted { $0.name < $1.name })]
                }
                return PackPrimaryGroup(title: pTitle,
                                        icon: icon(for: grouping, title: pTitle, lines: pLines),
                                        subgroups: subgroups)
            }
            .sorted { subGroupBefore($0.title, $1.title) }
    }

    /// One row — an item, or a whole Each person line — with all its interactions (toggle, tap-to-edit,
    /// drag + drop to regroup, long-press move menu, swipe-delete). Reused by the
    /// unpacked groups and the Packed section.
    @ViewBuilder
    private func packingRow(_ line: PackLine) -> some View {
        let item = line.items[0]
        let wholeLine = showsLines && line.kind == .each
        let delete = { deleting = PackingDeleteTarget(item, in: store.packing, onOneList: !wholeLine) }
        Group {
            if wholeLine {
                PackLineRow(line: line, subtitle: activeSub == nil ? PackingModel.eachPerson : nil,
                            tapsViaCaller: true, members: family.members,
                            onToggle: { copy in Task { await store.togglePacking(copy) } },
                            onTap: { editingItem = item })
            } else {
                PackingRow(item: item, icon: trips.icon(forCategory: item.category),
                           subtitle: activeSub == nil ? subtitle(for: item) : nil,
                           tickedBy: PackingModel.tickedByChild(item, members: family.members),
                           tapsViaCaller: true,
                           onToggle: { Task { await store.togglePacking(item) } },
                           onTap: { editingItem = item })
            }
        }
        .onTapGesture { editingItem = item }
        .draggable(item.id.uuidString)
        .dropDestination(for: String.self) { ids, _ in
            Task { await moveItems(ids, ontoItemLike: line) }
            return true
        }
        .contextMenu {
            Menu("Move to category") {
                ForEach(categoryMoveChoices, id: \.self) { c in
                    Button { Task { await move(item, category: category(titled: c)) } } label: {
                        Label(c, systemImage: (line.category ?? "Other") == c ? "checkmark" : trips.icon(forCategory: c))
                    }
                }
            }
            if line.kind == .each {
                // One copy can't be handed over; the editor changes who is on the line.
                Button("Who packs it", systemImage: "person.2") { editingItem = item }
            } else {
                Menu("Move to person") {
                    Button { Task { await move(item, member: .set(nil)) } } label: {
                        Label(PackingModel.shared, systemImage: item.memberID == nil ? "checkmark" : "person.2")
                    }
                    ForEach(travelerMembers) { m in
                        Button { Task { await move(item, member: .set(m.id)) } } label: {
                            Label(m.name, systemImage: item.memberID == m.id ? "checkmark" : "person")
                        }
                    }
                }
            }
            Button("Edit", systemImage: "pencil") { editingItem = item }
            Button("Delete", systemImage: "trash", role: .destructive, action: delete)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive, action: delete) {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    /// The collapsed-by-default "Packed" section pinned at the bottom — checked
    /// items, sub-grouped by the primary group-by.
    @ViewBuilder
    private var packedSection: some View {
        if !packedRows.isEmpty {
            Section {
                if packedExpanded {
                    ForEach(packedGroups, id: \.title) { g in
                        packedSubHeader(g.title)
                        ForEach(g.lines) { packingRow($0) }
                    }
                }
            } header: {
                Button { withAnimation(.snappy) { packedExpanded.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: packedExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                        Image(systemName: "checkmark.circle.fill").font(.footnote)
                        Text("Packed").font(.subheadline.weight(.semibold))
                        Text("· \(packedRows.count)").font(.caption).opacity(0.7)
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
                let first = sub.lines.first
                let each = showsLines && first?.kind == .each
                addContext = PackingAddContext(person: each ? nil : first?.items[0].memberID,
                                               category: first?.category, each: each)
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
        case .category: return item.memberID.flatMap { family.memberName(id: $0) } ?? PackingModel.shared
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
    /// The child who ticked it, marked with their avatar.
    var tickedBy: FamilyMember? = nil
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
                PackingName(name: item.item, quantity: item.quantity, done: item.checked)
                if let subtitle = subtitle?.nilIfBlank {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let tickedBy { ChildTickMark(child: tickedBy) }
            Image(systemName: icon).foregroundStyle(.secondary).font(.caption)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(tapsViaCaller ? .isButton : [])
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
