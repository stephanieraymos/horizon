import Foundation
import Supabase

/// Packing inserts that also work on a database without the quantity / pack_group / scope columns
/// (family migration 20261227190000: not applied yet, or rolled back). PostgREST refuses the whole write
/// there before touching a row (PGRST204), so the same rows are sent again without the new columns: the
/// items are saved as separate one-person or Shared rows, exactly as before the migration. A quantity
/// above 1 is never dropped silently: that write fails instead.
enum PackingWrites {
    /// An unknown column (PGRST204) or function (PGRST202): the migration is not there.
    static func isMissingSchema(_ error: Error) -> Bool {
        ["PGRST204", "PGRST202"].contains((error as? PostgrestError)?.code)
    }

    /// Inserts (or upserts) the rows and returns them as the database holds them.
    @discardableResult
    static func save(_ rows: [PackingItem], upsert: Bool = false) async throws -> [PackingItem] {
        let table = supabase.from("fam_trip_packing")
        do {
            if upsert { try await table.upsert(rows).execute() } else { try await table.insert(rows).execute() }
            return rows
        } catch {
            guard isMissingSchema(error), !rows.contains(where: { $0.quantity > 1 }) else { throw error }
            let old = rows.map(OriginalPackingRow.init(row:))
            let retry = supabase.from("fam_trip_packing")
            if upsert { try await retry.upsert(old).execute() } else { try await retry.insert(old).execute() }
            return rows.map { var row = $0; row.packGroup = nil; return row }
        }
    }

    @discardableResult
    static func insertTemplateItems(_ rows: [PackingTemplateItem]) async throws -> [PackingTemplateItem] {
        do {
            try await supabase.from("fam_packing_template_items").insert(rows).execute()
            return rows
        } catch {
            guard isMissingSchema(error), !rows.contains(where: { $0.quantity > 1 }) else { throw error }
            try await supabase.from("fam_packing_template_items")
                .insert(rows.map(OriginalPackingTemplateRow.init(row:))).execute()
            return rows.map { var row = $0; row.scope = .each; return row }
        }
    }
}

/// Editing a whole line needs the server function; there is no safe way to do it one request at a time.
struct PackingLinesUnavailable: LocalizedError {
    var errorDescription: String? { "Changing who packs an item isn't available yet." }
}
