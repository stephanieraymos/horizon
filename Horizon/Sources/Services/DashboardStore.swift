import Foundation
import Observation
import Supabase

/// Cross-trip data for the Home dashboard: the upcoming reservations across all trips
/// ("your flight is tomorrow"), which the Home agenda merges with plans, dates and countdowns.
@Observable
@MainActor
final class DashboardStore {
    /// Rows asked for. Was 6; the agenda is one list now, so it needs more than a glance.
    static let rowLimit = 50

    private(set) var upcomingReservations: [Reservation] = []

    /// A load has succeeded for this account. Unknown (false, no error) is "loading", never "empty".
    private(set) var hasLoaded = false
    /// The message of the last failed load, cleared by the next success. A failure keeps what was shown.
    private(set) var loadError: String?

    /// When the last SUCCESSFUL load finished (stamped after the await, never before).
    private var loadedAt: Date?
    /// One load on the wire; a second caller (a remount, a pull to refresh) joins it.
    @ObservationIgnored private var inFlight: Task<Void, Never>?

    /// Loads unless a load succeeded within `ttl` seconds. The sidebar shell remounts Home
    /// on every sidebar tap, so its `.task` would otherwise refetch each time.
    func loadIfStale(ttl: TimeInterval = 60) async {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < ttl { return }
        await load()
    }

    /// Sign-out or a different account (horizon#2).
    func resetForAccountChange() {
        inFlight?.cancel()
        inFlight = nil
        upcomingReservations = []
        loadedAt = nil
        hasLoaded = false
        loadError = nil
    }

    func load() async {
        #if DEBUG
        guard !DemoMode.isActive else { return }
        #endif
        if let inFlight { await inFlight.value; return }
        let task = Task { await self.fetch() }
        inFlight = task
        await task.value
        inFlight = nil
    }

    private func fetch() async {
        #if DEBUG
        PerfProbe.hit("load.dashboard")
        #endif
        let iso = ISO8601DateFormatter().string(from: Date())
        let epoch = LoadEpoch.current
        do {
            let rows: [Reservation] = try await supabase.from("fam_reservations")
                .select()
                .gte("start_at", value: iso)
                .order("start_at", ascending: true)
                .limit(Self.rowLimit)
                .execute()
                .value
            guard LoadFlight.isCurrent(epoch) else { return }
            upcomingReservations = rows
            loadedAt = Date()
            hasLoaded = true
            loadError = nil
        } catch {
            guard LoadFlight.isCurrent(epoch), !ActionErrors.isCancellation(error) else { return }
            // Never publish on failure: the rows already shown stay.
            loadError = error.localizedDescription
        }
    }

    #if DEBUG
    /// `-HorizonDemo`: sample reservations, and the store counts as loaded.
    func replaceForDemo(_ rows: [Reservation]) {
        upcomingReservations = rows
        hasLoaded = true
        loadError = nil
    }
    #endif
}
