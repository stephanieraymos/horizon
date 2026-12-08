import Foundation
import Observation
import Supabase

/// Cross-trip data for the Home dashboard — currently the next upcoming
/// reservations across all trips ("your flight is tomorrow").
@Observable
@MainActor
final class DashboardStore {
    private(set) var upcomingReservations: [Reservation] = []

    /// When the last SUCCESSFUL load finished (stamped after the await, never before).
    private var loadedAt: Date?

    /// Loads unless a load succeeded within `ttl` seconds. The sidebar shell remounts
    /// Home on every sidebar tap, so its `.task` would otherwise refetch each time.
    func loadIfStale(ttl: TimeInterval = 60) async {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < ttl { return }
        await load()
    }

    /// Sign-out or a different account (horizon#2).
    func resetForAccountChange() {
        upcomingReservations = []
        loadedAt = nil
    }

    func load() async {
        let iso = ISO8601DateFormatter().string(from: Date())
        let epoch = LoadEpoch.current
        do {
            let rows: [Reservation] = try await supabase.from("fam_reservations")
                .select()
                .gte("start_at", value: iso)
                .order("start_at", ascending: true)
                .limit(6)
                .execute()
                .value
            guard LoadFlight.isCurrent(epoch) else { return }
            upcomingReservations = rows
            loadedAt = Date()
        } catch {
            // Non-fatal — the dashboard just omits the reservations row.
        }
    }
}
