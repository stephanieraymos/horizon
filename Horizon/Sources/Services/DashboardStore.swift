import Foundation
import Observation
import Supabase

/// Cross-trip data for the Home dashboard: the upcoming reservations across all trips
/// ("your flight is tomorrow"), which the Home agenda merges with plans, dates and countdowns,
/// and the open to-dos of the upcoming plans ("Do next", redesign H2).
@Observable
@MainActor
final class DashboardStore {
    /// Rows asked for. Was 6; the agenda is one list now, so it needs more than a glance.
    static let rowLimit = 50

    /// Open to-dos fetched for the upcoming plans, capped at `todoRowLimit`, soonest due first.
    static let todoRowLimit = 60

    private(set) var upcomingReservations: [Reservation] = []
    /// Open (not done) to-dos of the plans in `todoScope`. Empty is "none" only once `hasLoadedTodos`.
    private(set) var openTodos: [TripTodo] = []
    private(set) var hasLoadedTodos = false
    /// The last to-do fetch failed (reservations may still have loaded). Kept apart from `loadError`.
    private(set) var todosFailed = false
    /// The plans whose to-dos are asked for: the upcoming ones (set by Home from its trips).
    private(set) var todoScope: [UUID] = []
    /// Packing counts by plan, for Home's hero. No entry = unknown (never shown as zero).
    private(set) var packingCounts: [UUID: PackingCount] = [:]
    @ObservationIgnored private var packingLoadedAt: [UUID: Date] = [:]
    @ObservationIgnored private var packingFlights: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var packingGeneration: [UUID: Int] = [:]
    static let packingRowLimit = 500
    /// Ticked here and not yet seen as done by a fetch, so a fetch that started before the write
    /// cannot bring the row back.
    @ObservationIgnored private var locallyDone: Set<UUID> = []
    /// For a tick whose write succeeded: the fetch number in flight at that moment. Only a fetch
    /// that STARTED after it is believed over the tick (so a to-do reopened in the plan returns).
    @ObservationIgnored private var confirmedAt: [UUID: Int] = [:]
    @ObservationIgnored private var fetchSeq = 0
    /// Bumped by every load; only the newest publishes.
    @ObservationIgnored private var loadGeneration = 0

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
        if let loadedAt, Date().timeIntervalSince(loadedAt) < ttl, !scopeChangedSinceLoad { return }
        await load()
    }

    /// Which plans' to-dos to read. A different set makes the next `loadIfStale` fetch again.
    func setTodoScope(_ ids: [UUID]) {
        guard ids != todoScope else { return }
        todoScope = ids
        scopeChangedSinceLoad = true
    }
    @ObservationIgnored private var scopeChangedSinceLoad = false

    /// A to-do was ticked (`done`) or the tick failed and is put back (`!done`).
    func noteTodo(_ todo: TripTodo, done: Bool) {
        if done {
            locallyDone.insert(todo.id)
            openTodos.removeAll { $0.id == todo.id }
        } else {
            locallyDone.remove(todo.id)
            confirmedAt[todo.id] = nil
            if !openTodos.contains(where: { $0.id == todo.id }) { openTodos.append(todo) }
        }
    }

    /// The tick's write succeeded: a fetch that starts from now on may be believed.
    func noteTodoWritten(_ todo: TripTodo) {
        guard locallyDone.contains(todo.id) else { return }
        confirmedAt[todo.id] = fetchSeq
    }

    private struct PackedRow: Decodable { let checked: Bool? }

    /// One plan's packed / total, single-flight and at most once a minute unless `force`.
    /// A failed or cut-off read publishes nothing.
    func loadPacking(tripID: UUID, force: Bool = false) async {
        #if DEBUG
        guard !DemoMode.isActive else { return }
        #endif
        if !force {
            if let flight = packingFlights[tripID] { await flight.value; return }
            if let at = packingLoadedAt[tripID], Date().timeIntervalSince(at) < 60 { return }
        }
        let generation = (packingGeneration[tripID] ?? 0) + 1
        packingGeneration[tripID] = generation
        let epoch = LoadEpoch.current
        let task = Task { [weak self] in
            #if DEBUG
            PerfProbe.hit("load.dashboard.packing")
            #endif
            let rows: [PackedRow]
            do {
                rows = try await supabase.from("fam_trip_packing")
                    .select("checked").eq("trip_id", value: tripID)
                    .order("id").limit(Self.packingRowLimit)
                    .execute().value
            } catch { return }
            guard let self, LoadFlight.isCurrent(epoch), self.packingGeneration[tripID] == generation,
                  rows.count < Self.packingRowLimit else { return }
            self.packingCounts[tripID] = PackingCount(packed: rows.filter { $0.checked == true }.count,
                                                      total: rows.count)
            self.packingLoadedAt[tripID] = Date()
        }
        packingFlights[tripID] = task
        await task.value
        if packingGeneration[tripID] == generation { packingFlights[tripID] = nil }
    }

    /// The plan page has this plan's rows on screen: take its count, and let no older read undo it.
    func notePacking(_ count: PackingCount, for tripID: UUID) {
        packingGeneration[tripID] = (packingGeneration[tripID] ?? 0) + 1
        packingFlights[tripID] = nil
        packingCounts[tripID] = count
        packingLoadedAt[tripID] = Date()
    }

    /// Sign-out or a different account (horizon#2).
    func resetForAccountChange() {
        inFlight?.cancel()
        inFlight = nil
        upcomingReservations = []
        openTodos = []
        hasLoadedTodos = false
        todosFailed = false
        todoScope = []
        packingFlights.values.forEach { $0.cancel() }
        packingFlights = [:]
        packingCounts = [:]
        packingLoadedAt = [:]
        packingGeneration = [:]
        scopeChangedSinceLoad = false
        locallyDone = []
        confirmedAt = [:]
        loadedAt = nil
        hasLoaded = false
        loadError = nil
    }

    /// `joining: false` after a write (a booking edited or deleted): a flight that began before the
    /// write may have read the old rows, so a fresh one replaces it and the older cannot publish.
    func load(joining: Bool = true) async {
        #if DEBUG
        guard !DemoMode.isActive else { return }
        #endif
        if joining, let inFlight { await inFlight.value; return }
        loadGeneration += 1
        let generation = loadGeneration
        let task = Task { await self.fetch(generation: generation) }
        inFlight = task
        await task.value
        if generation == loadGeneration { inFlight = nil }
    }

    private func fetch(generation: Int) async {
        fetchSeq += 1
        let seq = fetchSeq
        #if DEBUG
        PerfProbe.hit("load.dashboard")
        #endif
        let iso = ISO8601DateFormatter().string(from: Date())
        let epoch = LoadEpoch.current
        let scope = todoScope
        scopeChangedSinceLoad = false
        // The to-dos ride along with the reservations (one more request, only for upcoming plans).
        async let todoFetch = fetchOpenTodos(scope)
        do {
            let rows: [Reservation] = try await supabase.from("fam_reservations")
                .select()
                .gte("start_at", value: iso)
                .order("start_at", ascending: true)
                .limit(Self.rowLimit)
                .execute()
                .value
            let todos = await todoFetch
            guard LoadFlight.isCurrent(epoch), generation == loadGeneration else { return }
            upcomingReservations = rows
            publish(todos: todos, fetchSeq: seq)
            loadedAt = Date()
            hasLoaded = true
            loadError = nil
        } catch {
            _ = await todoFetch
            guard LoadFlight.isCurrent(epoch), generation == loadGeneration,
                  !ActionErrors.isCancellation(error) else { return }
            // Never publish on failure: the rows already shown stay.
            loadError = error.localizedDescription
        }
    }

    /// Open to-dos of `scope`, soonest due first (undated last), limited. nil = the fetch failed.
    /// An empty scope asks nothing.
    private func fetchOpenTodos(_ scope: [UUID]) async -> [TripTodo]? {
        guard !scope.isEmpty else { return [] }
        do {
            return try await supabase.from("fam_trip_todos")
                .select()
                .in("trip_id", values: scope.map(\.uuidString))
                .eq("done", value: false)
                .order("due_date", ascending: true, nullsFirst: false)
                .order("sort")
                .limit(Self.todoRowLimit)
                .execute()
                .value
        } catch { return nil }
    }

    /// A failed to-do fetch keeps the rows shown; it never blanks them.
    private func publish(todos: [TripTodo]?, fetchSeq seq: Int) {
        guard let todos else { todosFailed = true; return }
        // A confirmed tick is believed over a fetch that started after its write landed: that fetch
        // returning the to-do means it was reopened since, so it shows again.
        for id in Array(locallyDone) {
            if let c = confirmedAt[id], seq > c { locallyDone.remove(id); confirmedAt[id] = nil }
        }
        openTodos = todos.filter { !locallyDone.contains($0.id) }
        locallyDone.formIntersection(todos.map(\.id))
        confirmedAt = confirmedAt.filter { locallyDone.contains($0.key) }
        hasLoadedTodos = true
        todosFailed = false
    }

    #if DEBUG
    /// `-HorizonDemo`: sample reservations, and the store counts as loaded.
    func replaceForDemo(_ rows: [Reservation], todos: [TripTodo] = []) {
        upcomingReservations = rows
        openTodos = todos
        hasLoadedTodos = true
        hasLoaded = true
        loadError = nil
    }
    #endif
}
