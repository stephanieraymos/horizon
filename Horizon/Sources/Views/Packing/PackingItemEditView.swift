import SwiftUI

/// Add or edit a packing item: what it is, who packs it (Shared, Each person or One person), and a
/// quantity when there is more than one. Opened from one copy of an Each person line it edits the line.
struct PackingItemEditView: View {
    let store: TripDetailStore
    let trip: Trip
    let existing: PackingItem?
    /// Separate rows with the same name that become one Each person line on Save.
    var merging: MergeCandidate?
    var defaultPerson: UUID?
    var defaultCategory: String?
    var defaultEach = false

    @Environment(FamilyStore.self) private var family
    @Environment(TripsStore.self) private var trips
    @Environment(\.dismiss) private var dismiss

    private enum Who: CaseIterable { case shared, each, one }

    @State private var seeded = false
    @State private var line: PackLine?
    @State private var who: Who = .shared
    @State private var eachMembers: Set<UUID> = []
    @State private var person: UUID?
    @State private var item = ""
    @State private var quantity = 1
    @State private var categoryText = ""
    @State private var pendingIcon = "shippingbox"
    @State private var showIconPicker = false
    @State private var isSaving = false
    @State private var confirmingRemoval = false

    /// Who an Each person item can go to: the trip's travellers (never the whole family) and anyone
    /// already on the line.
    private var eachChoices: [FamilyMember] {
        let travelers = PackingModel.strictTravelers(of: trip, among: family.members)
        let already = Set((line?.memberIDs ?? []) + (merging?.items.compactMap(\.memberID) ?? []))
        return travelers + family.members.filter { m in already.contains(m.id) && !travelers.contains { $0.id == m.id } }
    }

    private var oneChoices: [FamilyMember] {
        let travelers = PackingModel.travelers(of: trip, among: family.members)
        return travelers + family.members.filter { m in m.id == person && !travelers.contains { $0.id == m.id } }
    }

    /// Nil while the choice is incomplete (nobody picked).
    private var audience: PackAudience? {
        switch who {
        case .shared: return .shared
        case .one: return person.map(PackAudience.one)
        case .each:
            let picked = eachChoices.map(\.id).filter(eachMembers.contains)
            return picked.isEmpty ? nil : .each(picked)
        }
    }

    private var name: String { item.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// How many people's lists lose the item when several copies become Shared or One person.
    private var removedLists: Int {
        guard let audience, who != .each else { return 0 }
        let copies = merging?.items ?? (line?.kind == .each ? line?.items : nil) ?? []
        guard copies.count > 1 else { return 0 }
        return Set(copies.compactMap(\.memberID)).subtracting(audience.members).count
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Item", text: $item)
                Section {
                    FlowLayout(spacing: 8) {
                        ForEach(Who.allCases, id: \.self) { w in
                            KindFilterChip(kind: .packing, label: label(w), active: who == w) { choose(w) }
                        }
                    }
                    switch who {
                    case .shared: EmptyView()
                    case .each: eachRows
                    case .one: onePicker
                    }
                } header: {
                    Text("Who packs it")
                } footer: {
                    Text(hint)
                }
                Section { PackQuantityField(quantity: $quantity) }
                Section("Category") {
                    ComboField(
                        placeholder: "Search or add a category",
                        text: $categoryText,
                        options: trips.packingCategories.map { .init(id: $0.id.uuidString, name: $0.name, icon: $0.icon) },
                        onAdd: { _ in showIconPicker = true })
                }
            }
            .navigationTitle(existing == nil && merging == nil ? "Add Item" : "Edit Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") {
                            if removedLists > 0 { confirmingRemoval = true } else { Task { await save() } }
                        }
                            .disabled(name.isEmpty || audience == nil)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
            .alert("This removes it from \(removedLists) \(removedLists == 1 ? "list" : "lists").",
                   isPresented: $confirmingRemoval) {
                Button("Save", role: .destructive) { Task { await save() } }
                Button("Cancel", role: .cancel) {}
            }
            .onAppear(perform: seed)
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

    // MARK: Who packs it

    private func label(_ w: Who) -> String {
        switch w {
        case .shared: PackingModel.shared
        case .each: PackingModel.eachPerson
        case .one: PackingModel.onePerson
        }
    }

    private var hint: String {
        switch who {
        case .shared: "Packed once for the whole group."
        case .each:
            line?.kind == .each
                ? "Name, category and quantity change on every list. Unticking someone removes it from theirs."
                : "On every chosen person's list. Each person ticks their own."
        case .one: "Only on this person's list."
        }
    }

    private func choose(_ w: Who) {
        who = w
        // All travellers to start with; she unticks the ones who don't need it.
        if w == .each, eachMembers.isEmpty {
            eachMembers = Set(PackingModel.strictTravelers(of: trip, among: family.members).map(\.id))
        }
    }

    @ViewBuilder private var eachRows: some View {
        if eachChoices.isEmpty {
            Text("Add travelers to this trip first, so each person can have their own.")
                .font(.callout).foregroundStyle(.secondary)
        }
        ForEach(eachChoices) { m in
            let on = eachMembers.contains(m.id)
            Button {
                if on { eachMembers.remove(m.id) } else { eachMembers.insert(m.id) }
            } label: {
                HStack {
                    PersonAvatar(name: m.name, avatarURL: m.avatarURL, size: 26)
                    Text(m.name).foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(on ? DataKind.packing.color : .secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
        let missing = PackingModel.namesWithoutPerson(of: trip, among: family.members)
        if !missing.isEmpty {
            Text("\(missing.formatted(.list(type: .and))) can't have a list yet. Add them in People first.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var onePicker: some View {
        Picker("For", selection: $person) {
            Text("Choose").tag(UUID?.none)
            ForEach(oneChoices) { Text($0.name).tag(UUID?.some($0.id)) }
        }
    }

    // MARK: Load and save

    private func seed() {
        guard !seeded else { return }
        seeded = true
        if let merging {
            item = merging.name; categoryText = merging.category ?? ""; quantity = merging.quantity
            who = .each
            eachMembers = Set(merging.items.compactMap(\.memberID))
        } else if let existing {
            let line = PackingModel.lines(store.packing).first { $0.items.contains { $0.id == existing.id } }
                ?? PackLine(id: existing.packGroup ?? existing.id, items: [existing])
            self.line = line
            item = existing.item; quantity = existing.quantity
            categoryText = existing.category ?? line?.category ?? ""
            switch line?.kind {
            case .each?: who = .each; eachMembers = Set(line?.memberIDs ?? [])
            case .one(let id)?: who = .one; person = id
            default: who = .shared
            }
        } else {
            categoryText = defaultCategory ?? ""
            person = defaultPerson
            if defaultEach { choose(.each) } else { who = defaultPerson == nil ? .shared : .one }
        }
    }

    private func save() async {
        guard let audience else { return }
        // Stay open on failure: the store reported it through ActionErrors.
        // A failed save brings Save back (no stuck spinner); success dismisses.
        if await SaveFlow.run(setSaving: { isSaving = $0 }, { await write(audience) }) { dismiss() }
    }

    private func write(_ audience: PackAudience) async -> Bool {
        let category = categoryText.nilIfBlank
        if let merging {
            return await store.setPackingLine(ids: merging.items.map(\.id), item: name, category: category,
                                              quantity: quantity, for: audience)
        }
        guard let existing else {
            return await store.addPackingLine(item: name, category: category, quantity: quantity, for: audience)
        }
        if let line, line.kind == .each || who == .each {
            let unchanged = audience.scope == line.audience.scope && Set(audience.members) == Set(line.memberIDs)
                && name == line.name && category == existing.category?.nilIfBlank && quantity == existing.quantity
            if unchanged { return true }
            return await store.setPackingLine(ids: line.items.map(\.id), item: name, category: category,
                                              quantity: quantity, for: audience)
        }
        // One row staying one row: only what she changed is written.
        var updated = existing
        updated.memberID = audience.members.first
        updated.item = name
        updated.category = category
        updated.quantity = quantity
        return await store.savePacking(updated, from: existing)
    }
}
