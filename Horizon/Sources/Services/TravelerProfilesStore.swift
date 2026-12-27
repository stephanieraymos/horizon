import Foundation
import Observation
import Supabase

/// Loads and persists per-member travel documents (`fam_traveler_profiles`).
@Observable
@MainActor
final class TravelerProfilesStore {
    private(set) var profiles: [TravelerProfile] = []
    var error: String?

    @ObservationIgnored private let flight = LoadFlight("load.travelerProfiles")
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
        #if DEBUG
        // Signed out, a load returns no rows and would wipe the sample documents.
        guard !DemoMode.isActive else { return }
        #endif
        let epoch = LoadEpoch.current
        do {
            let rows: [TravelerProfile] = try await supabase.from("fam_traveler_profiles")
                .select().order("member_id").limit(TripsStore.rowLimit).execute().value
            guard LoadFlight.isCurrent(epoch) else { return }
            profiles = rows
            freshness.markLoaded()
        } catch {
            guard LoadFlight.isCurrent(epoch), !ActionErrors.isCancellation(error) else { return }
            self.error = error.localizedDescription
        }
    }

    /// Sign-out or a different account: nothing of the old account survives.
    func resetForAccountChange() {
        flight.cancel(); freshness.reset()
        profiles = []; error = nil
    }

    #if DEBUG
    func replaceForDemo(_ rows: [TravelerProfile]) { profiles = rows }
    #endif

    func profile(for memberID: UUID) -> TravelerProfile? {
        profiles.first { $0.memberID == memberID }
    }

    @discardableResult
    func save(_ profile: TravelerProfile) async -> Bool {
        do {
            let saved: TravelerProfile = try await supabase.from("fam_traveler_profiles")
                .upsert(profile, onConflict: "member_id").select().single().execute().value
            flight.noteWrite()
            if let i = profiles.firstIndex(where: { $0.memberID == saved.memberID }) { profiles[i] = saved }
            else { profiles.append(saved) }
            return true
        } catch {
            self.error = error.localizedDescription
            ActionErrors.shared.report("save the travel documents", error)
            return false
        }
    }
}
