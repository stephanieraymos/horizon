import Foundation
import Observation
import Supabase

/// Loads and edits reusable packing templates (`fam_packing_templates` +
/// `fam_packing_template_items`). Applying a template inserts rows into a trip's
/// `fam_trip_packing` for the chosen travelers.
@Observable
@MainActor
final class PackingTemplatesStore {
    private(set) var templates: [PackingTemplate] = []
    /// template_id → its items (loaded lazily / after edits).
    private(set) var itemsByTemplate: [UUID: [PackingTemplateItem]] = [:]
    var error: String?

    @ObservationIgnored private let flight = LoadFlight("load.packingTemplates")
    @ObservationIgnored private var freshness = LoadFreshness()

    /// Loads only when the last SUCCESSFUL load is older than `maxAge`.
    func refreshIfStale(maxAge: TimeInterval = 60) async {
        guard !freshness.isFresh(maxAge: maxAge) else { return }
        await load()
    }

    /// Single-flight (horizon#2); publishes only on success, never across an
    /// account change.
    func load(joining: Bool = true) async {
        #if DEBUG
        guard !DemoMode.isActive else { return }
        #endif
        try? await flight.run(joining: joining) { [weak self] in
            await self?.performLoad()
        }
    }

    private func performLoad() async {
        let epoch = LoadEpoch.current
        do {
            let rows: [PackingTemplate] = try await supabase.from("fam_packing_templates")
                .select().order("name").limit(TripsStore.rowLimit).execute().value
            guard LoadFlight.isCurrent(epoch) else { return }
            templates = rows
        } catch {
            guard LoadFlight.isCurrent(epoch), !ActionErrors.isCancellation(error) else { return }
            self.error = error.localizedDescription
            return
        }
        if await loadItems() { freshness.markLoaded() }
    }

    /// True when the items arrived (and were published).
    @discardableResult
    private func loadItems() async -> Bool {
        let epoch = LoadEpoch.current
        do {
            // Items of every template; 5000 covers ~100 templates of 50 items.
            let rows: [PackingTemplateItem] = try await supabase
                .from("fam_packing_template_items").select()
                .order("template_id").order("sort").limit(5000).execute().value
            guard LoadFlight.isCurrent(epoch) else { return false }
            itemsByTemplate = Dictionary(grouping: rows, by: \.templateID)
            return true
        } catch { return false /* non-fatal */ }
    }

    #if DEBUG
    /// Demo mode only (`DemoMode`): a sample template without a fetch.
    func replaceForDemo(_ rows: [PackingTemplate], items: [PackingTemplateItem]) {
        templates = rows
        itemsByTemplate = Dictionary(grouping: items, by: \.templateID)
    }
    #endif

    /// Sign-out or a different account: nothing of the old account survives.
    func resetForAccountChange() {
        flight.cancel(); freshness.reset()
        templates = []; itemsByTemplate = [:]; error = nil
    }

    func items(for templateID: UUID) -> [PackingTemplateItem] {
        (itemsByTemplate[templateID] ?? []).sorted { $0.sort < $1.sort }
    }

    // MARK: - Template CRUD

    @discardableResult
    func createTemplate(familyID: UUID, name: String, icon: String, createdBy: UUID?) async -> PackingTemplate? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        do {
            let row: PackingTemplate = try await supabase.from("fam_packing_templates")
                .insert(PackingTemplate(familyID: familyID, name: trimmed, icon: icon, createdBy: createdBy))
                .select().single().execute().value
            flight.noteWrite()
            templates.append(row); templates.sort { $0.name < $1.name }
            itemsByTemplate[row.id] = []
            return row
        } catch { self.error = error.localizedDescription; ActionErrors.shared.report("create the template", error); return nil }
    }

    func renameTemplate(_ template: PackingTemplate, name: String, icon: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        struct P: Encodable { let name: String; let icon: String; let updated_at: Date }
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_packing_templates")
                .update(P(name: trimmed, icon: icon, updated_at: Date())).eq("id", value: template.id)
                .select("id").execute().value
            try WrittenRows.require(rows)
            flight.noteWrite()
            if let i = templates.firstIndex(where: { $0.id == template.id }) {
                templates[i].name = trimmed; templates[i].icon = icon
                templates.sort { $0.name < $1.name }
            }
        } catch { self.error = error.localizedDescription; ActionErrors.shared.report("rename the template", error) }
    }

    func deleteTemplate(_ template: PackingTemplate) async {
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_packing_templates").delete()
                .eq("id", value: template.id).select("id").execute().value
            try WrittenRows.require(rows)
            flight.noteWrite()
            templates.removeAll { $0.id == template.id }
            itemsByTemplate.removeValue(forKey: template.id)
        } catch { self.error = error.localizedDescription; ActionErrors.shared.report("delete the template", error) }
    }

    // MARK: - Item CRUD

    @discardableResult
    func addItem(templateID: UUID, item: String, category: String?,
                 scope: PackingTemplateItem.Scope = .each, quantity: Int = 1) async -> Bool {
        let trimmed = item.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        let sort = (itemsByTemplate[templateID]?.map(\.sort).max() ?? -1) + 1
        do {
            let rows = try await PackingWrites.insertTemplateItems([PackingTemplateItem(
                templateID: templateID, item: trimmed, category: category, sort: sort,
                scope: scope, quantity: quantity)])
            flight.noteWrite()
            itemsByTemplate[templateID, default: []].append(contentsOf: rows)
            return true
        } catch { self.error = error.localizedDescription; ActionErrors.shared.report("add the item", error); return false }
    }

    /// Saves an edited item (name, category, scope, quantity).
    @discardableResult
    func updateItem(_ item: PackingTemplateItem) async -> Bool {
        struct P: Encodable {
            let row: PackingTemplateItem
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: PackingTemplateItem.CodingKeys.self)
                try c.encode(row.item, forKey: .item)
                try c.encode(row.category, forKey: .category)   // an explicit null clears it
                try c.encode(row.scope, forKey: .scope)
                try c.encode(row.quantity, forKey: .quantity)
            }
        }
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_packing_template_items")
                .update(P(row: item)).eq("id", value: item.id).select("id").execute().value
            try WrittenRows.require(rows)
            flight.noteWrite()
            if let i = itemsByTemplate[item.templateID]?.firstIndex(where: { $0.id == item.id }) {
                itemsByTemplate[item.templateID]?[i] = item
            }
            return true
        } catch { self.error = error.localizedDescription; ActionErrors.shared.report("update the item", error); return false }
    }

    func deleteItem(_ item: PackingTemplateItem) async {
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_packing_template_items").delete()
                .eq("id", value: item.id).select("id").execute().value
            try WrittenRows.require(rows)
            flight.noteWrite()
            itemsByTemplate[item.templateID]?.removeAll { $0.id == item.id }
        } catch { self.error = error.localizedDescription; ActionErrors.shared.report("delete the item", error) }
    }

    /// Creates a template from an existing trip's packing items (deduped by name; Shared stays Shared).
    @discardableResult
    func createTemplate(fromPacking packing: [PackingItem], familyID: UUID,
                        name: String, icon: String, createdBy: UUID?) async -> PackingTemplate? {
        guard let template = await createTemplate(familyID: familyID, name: name, icon: icon, createdBy: createdBy)
        else { return nil }
        let rows = PackingModel.templateItems(from: packing, templateID: template.id)
        guard !rows.isEmpty else { return template }
        do {
            let saved = try await PackingWrites.insertTemplateItems(rows)
            flight.noteWrite()
            itemsByTemplate[template.id] = saved
        } catch {
            self.error = error.localizedDescription
            ActionErrors.shared.report("save the template", error)
            // Don't leave an empty template behind: her retry would make a second one.
            let removed: [WrittenRow]? = try? await supabase.from("fam_packing_templates").delete()
                .eq("id", value: template.id).select("id").execute().value
            if let removed, !removed.isEmpty {
                flight.noteWrite()
                templates.removeAll { $0.id == template.id }
                itemsByTemplate.removeValue(forKey: template.id)
            }
            return nil
        }
        return template
    }
}
