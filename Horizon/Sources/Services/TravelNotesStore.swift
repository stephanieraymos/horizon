import Foundation
import Observation
import Supabase

/// Reusable travel-knowledge notes (fam_travel_notes), family-scoped.
@Observable
@MainActor
final class TravelNotesStore {
    var notes: [TravelNote] = []
    var errorMessage: String?

    @ObservationIgnored private let flight = LoadFlight("load.travelNotes")
    @ObservationIgnored private var freshness = LoadFreshness()

    /// Loads only when the last SUCCESSFUL load is older than `maxAge`.
    func refreshIfStale(maxAge: TimeInterval = 60) async {
        guard !freshness.isFresh(maxAge: maxAge) else { return }
        await load()
    }

    /// Single-flight (horizon#2); publishes only on success, never across an
    /// account change.
    func load(joining: Bool = true) async {
        try? await flight.run(joining: joining) { [weak self] in
            await self?.performLoad()
        }
    }

    private func performLoad() async {
        let epoch = LoadEpoch.current
        do {
            let rows: [TravelNote] = try await supabase.from("fam_travel_notes")
                .select().order("updated_at", ascending: false)
                .limit(TripsStore.rowLimit).execute().value
            guard LoadFlight.isCurrent(epoch) else { return }
            notes = rows
            freshness.markLoaded()
        } catch {
            guard LoadFlight.isCurrent(epoch), !ActionErrors.isCancellation(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Sign-out or a different account: nothing of the old account survives.
    func resetForAccountChange() {
        flight.cancel(); freshness.reset()
        notes = []; errorMessage = nil
    }

    @discardableResult
    func save(_ note: TravelNote) async -> Bool {
        do {
            try await supabase.from("fam_travel_notes").upsert(note).execute()
            flight.noteWrite()
            await load(joining: false)
            return true
        } catch {
            errorMessage = error.localizedDescription
            ActionErrors.shared.report("save the note", error)
            return false
        }
    }

    func delete(_ note: TravelNote) async {
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_travel_notes").delete()
                .eq("id", value: note.id).select("id").execute().value
            try WrittenRows.require(rows)
            flight.noteWrite()
            notes.removeAll { $0.id == note.id }
        } catch {
            errorMessage = error.localizedDescription
            ActionErrors.shared.report("delete the note", error)
        }
    }
}
