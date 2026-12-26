import Foundation
import Observation
import Supabase

/// Loads and persists date-night plans from the shared `fam_dates` table. RLS
/// scopes every query to the caller's family. Ideas → scheduled outings → rated
/// memories. (TheGlade's local reminders + calendar-invite side effects are not
/// ported; Horizon just owns the data.)
@Observable
@MainActor
final class DateNightsStore {
    private(set) var dates: [DateNight] = []
    var error: String?
    /// False until a load SUCCEEDS, so the Dates tab can tell loading from empty; a failed
    /// load never sets it. `loadError` (cleared by the next success) lets it show "failed".
    private(set) var hasLoaded = false
    private(set) var loadError: String?

    /// Ideas = idea_only true, no scheduled_at.
    var ideas: [DateNight] {
        dates.filter { $0.ideaOnly }.sorted { $0.title < $1.title }
    }
    /// Upcoming = scheduled_at >= now.
    var upcoming: [DateNight] {
        let now = Date()
        return dates
            .filter { !$0.ideaOnly && ($0.scheduledAt ?? .distantPast).isOnOrAfter(now) }
            .sorted { ($0.scheduledAt ?? .distantPast) < ($1.scheduledAt ?? .distantPast) }
    }
    /// Past = scheduled_at < now.
    var past: [DateNight] {
        let now = Date()
        return dates
            .filter { !$0.ideaOnly && ($0.scheduledAt ?? .distantFuture) < now }
            .sorted { ($0.scheduledAt ?? .distantPast) > ($1.scheduledAt ?? .distantPast) }
    }

    /// The load on the wire. A second caller (appear + foreground, a remount) joins
    /// it instead of sending another request.
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    /// Publishes only a successful answer: a failure keeps the rows already shown.
    func load() async {
        #if DEBUG
        guard !DemoMode.isActive else { return }
        #endif
        if let loadTask { await loadTask.value; return }
        let task = Task { await performLoad() }
        loadTask = task
        await task.value
        // Clear only our own task: after an account change a newer load may own it.
        if loadTask == task { loadTask = nil }
    }

    private func performLoad() async {
        let epoch = LoadEpoch.current
        do {
            let rows: [DateNight] = try await supabase
                .from("fam_dates")
                .select()
                .order("scheduled_at", ascending: false)
                .limit(500)
                .execute()
                .value
            // An account change during the await: never show the old account's dates.
            guard LoadFlight.isCurrent(epoch) else { return }
            dates = rows
            hasLoaded = true
            loadError = nil
        } catch {
            guard LoadFlight.isCurrent(epoch) else { return }
            loadError = error.localizedDescription
            self.error = error.localizedDescription
        }
    }

    /// Sign-out or a different account (horizon#2). A load still on the wire
    /// finds the epoch moved and does not publish.
    func resetForAccountChange() {
        loadTask = nil
        dates = []
        error = nil
        hasLoaded = false
        loadError = nil
    }

    #if DEBUG
    /// Demo mode only (`DemoMode`): replace the rows without a fetch.
    func replaceForDemo(_ rows: [DateNight]) { dates = rows; hasLoaded = true }
    #endif

    @discardableResult
    func save(_ date: DateNight, movieChanged: Bool) async -> Bool {
        let payload = DateUpsert(date: date, movieChanged: movieChanged)
        do {
            let saved: DateNight = try await supabase
                .from("fam_dates")
                .upsert(payload, onConflict: "id")
                .select()
                .single()
                .execute()
                .value
            if let idx = dates.firstIndex(where: { $0.id == saved.id }) {
                dates[idx] = saved
            } else {
                dates.append(saved)
            }
            return true
        } catch {
            self.error = error.localizedDescription
            ActionErrors.shared.report("save the date", error)
            return false
        }
    }

    @discardableResult
    func delete(_ date: DateNight) async -> Bool {
        struct Deleted: Decodable { let id: UUID }
        do {
            let deleted: [Deleted] = try await supabase.from("fam_dates")
                .delete()
                .eq("id", value: date.id)
                .select("id")
                .execute()
                .value
            // RLS refuses by matching no rows, not by erroring.
            guard !deleted.isEmpty else {
                self.error = "This date couldn't be deleted."
                return false
            }
            dates.removeAll { $0.id == date.id }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
