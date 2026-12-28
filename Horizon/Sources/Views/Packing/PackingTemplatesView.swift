import SwiftUI

/// Manage reusable packing templates: create, rename, edit items, delete.
struct PackingTemplatesView: View {
    @Environment(PackingTemplatesStore.self) private var store
    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss

    @State private var creating = false
    @State private var newName = ""
    @State private var newIcon = "suitcase.fill"
    @State private var showIconPicker = false

    var body: some View {
        NavigationStack {
            List {
                if store.templates.isEmpty {
                    ContentUnavailableView("No templates yet", systemImage: "suitcase",
                        description: Text("Create a reusable list — Beach, Disneyland, camping — and apply it to any trip."))
                } else {
                    ForEach(store.templates) { template in
                        NavigationLink {
                            TemplateDetailView(template: template)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: template.icon)
                                    .foregroundStyle(Theme.Colors.brand).frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(template.name).font(.headline)
                                    Text("\(store.items(for: template.id).count) items")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await store.deleteTemplate(template) }
                            } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                }
            }
            .navigationTitle("Packing Templates")
            #if !targetEnvironment(macCatalyst)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .primaryAction) {
                    Button("New template", systemImage: "plus") { newName = ""; newIcon = "suitcase.fill"; creating = true }
                }
            }
            .task { await store.refreshIfStale() }
            .alert("New Template", isPresented: $creating) {
                TextField("Name (e.g. Beach)", text: $newName)
                Button("Create") {
                    guard let fid = family.familyID else { return }
                    guard !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    Task {
                        // A failed create brings the prompt back with the name kept.
                        if await store.createTemplate(familyID: fid, name: newName, icon: newIcon,
                                                      createdBy: family.currentMember?.userID) == nil {
                            creating = true
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

/// Shared or Each person, for a template item.
private struct TemplateScopeChips: View {
    @Binding var scope: PackingTemplateItem.Scope

    var body: some View {
        FlowLayout(spacing: 8) {
            KindFilterChip(kind: .packing, label: PackingModel.shared, active: scope == .shared) { scope = .shared }
            KindFilterChip(kind: .packing, label: PackingModel.eachPerson, active: scope == .each) { scope = .each }
        }
    }
}

/// Edit one template item: name, who packs it, quantity, category.
private struct TemplateItemEditView: View {
    let existing: PackingTemplateItem
    @Environment(PackingTemplatesStore.self) private var store
    @Environment(TripsStore.self) private var trips
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PackingTemplateItem
    @State private var category: String
    @State private var isSaving = false

    init(existing: PackingTemplateItem) {
        self.existing = existing
        _draft = State(initialValue: existing)
        _category = State(initialValue: existing.category ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Item", text: $draft.item)
                Section("Who packs it") { TemplateScopeChips(scope: $draft.scope) }
                Section { PackQuantityField(quantity: $draft.quantity) }
                Section("Category") {
                    ComboField(
                        placeholder: "Category (optional)",
                        text: $category,
                        options: trips.packingCategories.map { .init(id: $0.id.uuidString, name: $0.name, icon: $0.icon) },
                        onPick: { category = $0.name })
                }
            }
            .navigationTitle("Edit Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving { ProgressView() } else {
                        Button("Save") { Task { await save() } }.disabled(draft.item.nilIfBlank == nil)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func save() async {
        var updated = draft
        updated.item = draft.item.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.category = category.nilIfBlank
        guard updated != existing else { dismiss(); return }
        if await SaveFlow.run(setSaving: { isSaving = $0 }, { await store.updateItem(updated) }) { dismiss() }
    }
}

/// Edit one template's items (add / edit / remove).
struct TemplateDetailView: View {
    let template: PackingTemplate
    @Environment(PackingTemplatesStore.self) private var store
    @Environment(TripsStore.self) private var trips

    @State private var newItem = ""
    @State private var newCategory = ""
    @State private var newScope: PackingTemplateItem.Scope = .each
    @State private var newQuantity = 1
    @State private var editing: PackingTemplateItem?

    var body: some View {
        List {
            Section {
                ForEach(store.items(for: template.id)) { item in
                    Button { editing = item } label: {
                        HStack(spacing: 10) {
                            Image(systemName: trips.icon(forCategory: item.category))
                                .foregroundStyle(.secondary).frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                PackingName(name: item.item, quantity: item.quantity)
                                Text([item.scope == .shared ? PackingModel.shared : PackingModel.eachPerson,
                                      item.category?.nilIfBlank].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { idxSet in
                    let items = store.items(for: template.id)
                    for i in idxSet { Task { await store.deleteItem(items[i]) } }
                }
            } header: { Text("Items") }

            Section("Add item") {
                TextField("Item", text: $newItem)
                ComboField(
                    placeholder: "Category (optional)",
                    text: $newCategory,
                    options: trips.packingCategories.map { .init(id: $0.id.uuidString, name: $0.name, icon: $0.icon) },
                    onPick: { newCategory = $0.name })
                TemplateScopeChips(scope: $newScope)
                PackQuantityField(quantity: $newQuantity)
                Button("Add") {
                    Task {
                        // A failed add keeps what she typed.
                        if await store.addItem(templateID: template.id, item: newItem, category: newCategory.nilIfBlank,
                                               scope: newScope, quantity: newQuantity) {
                            newItem = ""; newCategory = ""; newQuantity = 1
                        }
                    }
                }
                .disabled(newItem.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .sheet(item: $editing) { TemplateItemEditView(existing: $0) }
        .navigationTitle(template.name)
        #if !targetEnvironment(macCatalyst)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// Apply a template to the current trip for chosen travelers.
struct ApplyTemplateSheet: View {
    let store: TripDetailStore
    let travelerNames: [String]

    @Environment(PackingTemplatesStore.self) private var templates
    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTemplate: PackingTemplate?
    @State private var selectedMembers: Set<UUID> = []
    @State private var isApplying = false
    @State private var manageTemplates = false

    private var travelers: [FamilyMember] {
        let names = Set(travelerNames.map { $0.lowercased() })
        return family.members.filter { names.contains($0.name.lowercased()) }
    }

    /// Who can be picked: the travellers, or the whole family when none of them is in People. Only
    /// travellers start picked, so a template never lands on the whole family by itself.
    private var eligibleMembers: [FamilyMember] { travelers.isEmpty ? family.members : travelers }

    /// Shared items need nobody; anything else goes on the chosen people's lists.
    private var needsPeople: Bool {
        guard let selectedTemplate else { return true }
        return templates.items(for: selectedTemplate.id).contains { $0.scope == .each }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Template") {
                    if templates.templates.isEmpty {
                        Text("No templates yet.").foregroundStyle(.secondary)
                    }
                    ForEach(templates.templates) { t in
                        Button {
                            selectedTemplate = t
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: t.icon).foregroundStyle(Theme.Colors.brand).frame(width: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(t.name).foregroundStyle(.primary)
                                    Text("\(templates.items(for: t.id).count) items")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedTemplate?.id == t.id {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.Colors.brand)
                                }
                            }
                        }
                    }
                    Button("Manage templates…") { manageTemplates = true }
                        .font(.subheadline)
                }

                Section {
                    ForEach(eligibleMembers) { m in
                        Button {
                            if selectedMembers.contains(m.id) { selectedMembers.remove(m.id) }
                            else { selectedMembers.insert(m.id) }
                        } label: {
                            HStack {
                                PersonAvatar(name: m.name, avatarURL: m.avatarURL, size: 26)
                                Text(m.name).foregroundStyle(.primary)
                                Spacer()
                                if selectedMembers.contains(m.id) {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.Colors.brand)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Add to")
                } footer: {
                    Text("Each person items go on these lists. Shared items are added once.")
                }
            }
            .navigationTitle("Apply Template")
            #if !targetEnvironment(macCatalyst)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await apply() }
                    } label: { if isApplying { ProgressView() } else { Text("Apply") } }
                    .disabled(isApplying || selectedTemplate == nil || (needsPeople && selectedMembers.isEmpty))
                }
            }
            .task {
                await templates.refreshIfStale()
                await family.refreshIfStale()
                // Pre-select everyone on the trip.
                selectedMembers = Set(travelers.map(\.id))
            }
            .sheet(isPresented: $manageTemplates) { PackingTemplatesView() }
        }
    }

    private func apply() async {
        guard let template = selectedTemplate else { return }
        isApplying = true
        // Traveller order, so the rows are always built the same way.
        let added = await store.applyTemplate(items: templates.items(for: template.id),
                                              to: eligibleMembers.map(\.id).filter(selectedMembers.contains))
        isApplying = false
        if added != nil { dismiss() }
    }
}

/// Prompts for a name, then saves the trip's current packing list as a template.
struct SaveAsTemplateSheet: View {
    let packing: [PackingItem]

    @Environment(PackingTemplatesStore.self) private var templates
    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Template name", text: $name)
                } footer: {
                    Text("Saves \(uniqueCount) unique item\(uniqueCount == 1 ? "" : "s") from this trip as a reusable template, Shared or Each person and with quantities.")
                }
            }
            .navigationTitle("Save as Template")
            #if !targetEnvironment(macCatalyst)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: { if isSaving { ProgressView() } else { Text("Save") } }
                    .disabled(isSaving || name.trimmingCharacters(in: .whitespaces).isEmpty || packing.isEmpty)
                }
            }
        }
    }

    private var uniqueCount: Int {
        PackingModel.templateItems(from: packing, templateID: UUID()).count
    }

    private func save() async {
        guard let fid = family.familyID else { return }
        isSaving = true
        let saved = await templates.createTemplate(fromPacking: packing, familyID: fid, name: name,
                                                   icon: "suitcase.fill", createdBy: family.currentMember?.userID)
        isSaving = false
        if saved != nil { dismiss() }
    }
}
