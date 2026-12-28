import Foundation
import Observation
import os
import Supabase

/// Per-trip sub-data: typed reservations + day-by-day itinerary. One instance
/// per open TripDetailView.
@Observable
@MainActor
final class TripDetailStore {
    let tripID: UUID
    var reservations: [Reservation] = []
    var itinerary: [ItineraryDay] = []
    var packing: [PackingItem] = []
    var expenses: [Expense] = []
    /// Bread's bank links for this trip (the trip-link table, read-only here). nil = not
    /// loaded or the fetch failed, which is NOT "no links": totals then use typed amounts.
    var bankMarks: [TripTxnLink]?
    /// Pairs she dismissed in Bread (read-only). nil = unknown: nothing is inferred from it.
    var pairDismissals: [TripPairDismissal]?
    /// Links she chose to "Count separately" on this device (never written to the DB).
    private(set) var dismissedBankLinks: Set<UUID> = []
    var splits: [ExpenseSplit] = []
    var documents: [TripDocument] = []
    var todos: [TripTodo] = []
    var tripPlaces: [TripPlace] = []
    var links: [EventLink] = []
    var isLoading = false
    /// True once a load has published its core rows (reservations and itinerary). The trip page
    /// shows a skeleton until then: unknown is not empty.
    private(set) var hasLoaded = false
    /// The first load(s) could not read the core rows and nothing has ever published. Cleared by
    /// the next load; a later failure after a good load keeps the rows and never sets this.
    private(set) var loadFailed = false
    /// The newest load read the core rows (reservations and itinerary) and published them. False
    /// while one runs, after one that failed or was beaten by a write. `loadFresh` reads it.
    private(set) var lastLoadReadCore = false
    /// The other collections a load has published at least once. Until then their empty array is
    /// unknown, not "none" (the Overview shows no count for it).
    enum Part: Hashable { case packing, documents, todos, tripPlaces, links, expenses }
    private(set) var loadedParts: Set<Part> = []
    var errorMessage: String?
    /// Non-blocking note shown on the packing list when new items could not get
    /// their Orbit task because the family Packing list is missing or ambiguous.
    /// Shown at most once per store; the items themselves saved fine.
    var packingTaskNotice: String?
    private var didShowPackingTaskNotice = false

    /// The signed-in member, set by TripDetailView from FamilyStore. Decides who may
    /// write expenses and splits (`TripExpensePermission`, horizon#7).
    var currentMember: FamilyMember?

    init(tripID: UUID) {
        self.tripID = tripID
        #if DEBUG
        // Signed out, the live fetches return nothing; demo mode shows sample rows.
        if DemoMode.isActive {
            fetchSnapshot = { store in
                var snapshot = DemoMode.detailSnapshot(tripID: store.tripID)
                // A reload keeps the ticks and edits made on screen, as the server would.
                if store.loadedParts.contains(.packing) { snapshot.packing = store.packing }
                return snapshot
            }
        }
        #endif
    }

    /// A failed USER action: kept in `errorMessage` and shown once through
    /// ActionErrors (no view reads `errorMessage`, so this is the only alert).
    /// Background fetches stay silent and never come through here.
    /// False when the caller reports failures its own way: an App Intent throws,
    /// so Siri says it, and an in-app alert on top would report it twice.
    @ObservationIgnored var reportsFailures = true

    func failed(_ action: String, _ error: Error) {
        errorMessage = error.localizedDescription
        if reportsFailures { ActionErrors.shared.report(action, error) }
    }

    private struct IDRow: Decodable { let id: UUID }

    /// RLS answers a refused UPDATE/DELETE (or the update half of an upsert) with
    /// 2xx and no rows, so every expense write asks for its row back and an empty
    /// answer is a refusal, not a save.
    private func requireRows(_ rows: [IDRow]) throws {
        if rows.isEmpty { throw ExpenseWriteRefused() }
    }

    /// Single-flight: a second caller (a re-appear while the first load runs) joins it.
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// Bumped by every flight that starts. Only the newest flight publishes and
    /// clears `loadTask`, so an older flight that answers late never puts rows
    /// read BEFORE a write back over the ones read after it.
    @ObservationIgnored private var loadGeneration = 0
    /// Bumped by every write that changes the arrays in place (no reload), so a
    /// load that started before it cannot publish rows read before it.
    @ObservationIgnored private var writeCount = 0
    /// Internal (not private) so tests can land a write mid-flight.
    func noteWrite() { writeCount += 1 }

    /// `-HorizonDemo` (signed out): a write changes only what is on screen. True means "done,
    /// don't call the server or reload". Always false in release.
    private func appliedInDemo(_ apply: () -> Void = {}) -> Bool {
        #if DEBUG
        if DemoMode.isActive {
            noteWrite()
            apply()
            return true
        }
        #endif
        return false
    }

    /// Itinerary writes build a whole day row from `itinerary`, so two running at once (two quick
    /// ticks, a tick and a Home booking save) would each start from the same stale copy and the
    /// second would undo the first. They run one at a time, in order.
    @ObservationIgnored private var itineraryLocked = false
    @ObservationIgnored private var itineraryWaiters: [CheckedContinuation<Void, Never>] = []
    private func withItineraryLock<T>(_ body: () async -> T) async -> T {
        if itineraryLocked {
            await withCheckedContinuation { itineraryWaiters.append($0) }
        } else {
            itineraryLocked = true
        }
        let result = await body()
        if itineraryWaiters.isEmpty { itineraryLocked = false } else { itineraryWaiters.removeFirst().resume() }
        return result
    }

    /// The itinerary as the server has it right now, or nil when it cannot be read.
    private func freshItinerary() async -> [ItineraryDay]? {
        if let fetchSnapshot { return await fetchSnapshot(self).itinerary }
        return await fetchItinerary()
    }

    /// A flight refetches at most this many times in all when writes keep landing
    /// while it is on the wire.
    static let maxFetchesPerFlight = 3
    /// After a flight gave up because of writes, a follow-up load is scheduled this
    /// long later, up to `maxFollowUps` in a row (reset by any flight that publishes).
    static let followUpDelay: Duration = .milliseconds(600)
    static let maxFollowUps = 5
    @ObservationIgnored private var followUpsInARow = 0
    /// Tests read it: how many follow-ups were scheduled since the last publish.
    var pendingFollowUps: Int { followUpsInARow }

    /// What one load read. nil = that fetch failed, and the rows on screen stay.
    struct LoadSnapshot {
        var reservations: [Reservation]?
        var itinerary: [ItineraryDay]?
        var packing: [PackingItem]?
        var documents: [TripDocument]?
        var todos: [TripTodo]?
        var tripPlaces: [TripPlace]?
        var links: [EventLink]?
        /// Expenses and their splits, together or not at all.
        var expenses: (items: [Expense], splits: [ExpenseSplit])?
        /// Bank links; published only together with `expenses`, and nil keeps the last ones.
        var bankMarks: [TripTxnLink]?
        /// Bread's "not this pair" rows; same publish rule as `bankMarks`.
        var pairDismissals: [TripPairDismissal]?
    }

    /// Tests only: replaces the live fetches, which need a signed-in client.
    @ObservationIgnored var fetchSnapshot: (@MainActor (TripDetailStore) async -> LoadSnapshot)?

    /// `joining: true` (appear, refresh) shares a load already running.
    /// Every reload AFTER A WRITE passes `joining: false`: a flight that started
    /// before the write may have read the table before it, so a fresh flight
    /// replaces it and the older one can no longer publish.
    func load(joining: Bool = true) async {
        if joining, let loadTask { return await loadTask.value }
        loadGeneration += 1
        let generation = loadGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            isLoading = true
            lastLoadReadCore = false
            if !hasLoaded { loadFailed = false }
            var published = false
            // A local write that lands while a fetch is on the wire means its rows
            // may predate the write: publishing them would undo what the write put
            // on screen. Fetch again (the write is on the server by then) instead
            // of throwing the snapshot away and leaving the trip stale or empty.
            for _ in 0..<Self.maxFetchesPerFlight {
                let writesAtStart = writeCount
                let snapshot: LoadSnapshot
                if let fetchSnapshot { snapshot = await fetchSnapshot(self) } else { snapshot = await fetchAll() }
                // A newer flight started while this one ran: it owns publishing,
                // `isLoading`, `loadTask` and any follow-up.
                guard generation == loadGeneration else { return }
                if writesAtStart == writeCount {
                    apply(snapshot)
                    if snapshot.reservations != nil, snapshot.itinerary != nil {
                        hasLoaded = true
                        lastLoadReadCore = true
                        loadFailed = false
                    } else if !hasLoaded {
                        loadFailed = true
                    }
                    published = true
                    break
                }
            }
            isLoading = false
            loadTask = nil
            if published {
                followUpsInARow = 0
            } else {
                // Still contended after every try: publish nothing, but never leave
                // it at that. A later load is guaranteed (bounded, so a store whose
                // writes never stop cannot loop forever; the next appear retries).
                scheduleFollowUp()
            }
        }
        loadTask = task
        await task.value
    }

    /// A fresh read of the plan for a caller about to write from it (Home's booking edit and
    /// delete): a new flight, never a join, and true only when it read the core rows.
    func loadFresh() async -> Bool {
        await load(joining: false)
        return lastLoadReadCore
    }

    private func scheduleFollowUp() {
        guard followUpsInARow < Self.maxFollowUps else { return }
        followUpsInARow += 1
        let scheduledAt = loadGeneration
        Task { [weak self] in
            try? await Task.sleep(for: Self.followUpDelay)
            // Any flight started since (a post-write reload, an appear) already
            // covers it; the store going away cancels nothing it still needs.
            guard let self, self.loadGeneration == scheduledAt else { return }
            await self.load(joining: false)
        }
    }

    /// All independent fetches run concurrently; only splits depends on the
    /// loaded expenses (needs their ids), so it's awaited after.
    private func fetchAll() async -> LoadSnapshot {
        async let res = fetchReservations()
        async let days = fetchItinerary()
        async let pack = fetchPacking()
        async let exp = fetchExpenses()
        async let docs = fetchDocuments()
        async let td = fetchTodos()
        async let tp = fetchTripPlaces()
        async let lk = fetchLinks()
        async let bank = fetchBankMarks()
        var snapshot = LoadSnapshot(reservations: await res, itinerary: await days, packing: await pack,
                                    documents: await docs, todos: await td, tripPlaces: await tp,
                                    links: await lk)
        if let loadedExpenses = await exp {
            let ids = loadedExpenses.map(\.id)
            async let sp = fetchSplits(for: ids)
            async let dm = fetchPairDismissals(for: ids)
            if let loadedSplits = await sp { snapshot.expenses = (loadedExpenses, loadedSplits) }
            snapshot.pairDismissals = await dm
        }
        snapshot.bankMarks = await bank
        return snapshot
    }

    /// A failed fetch keeps what is on screen (nil = failed), never blanks it.
    private func apply(_ s: LoadSnapshot) {
        if let v = s.reservations { reservations = v }
        if let v = s.itinerary { itinerary = v }
        if let v = s.packing { packing = v; loadedParts.insert(.packing) }
        if let v = s.documents { documents = v; loadedParts.insert(.documents) }
        if let v = s.todos { todos = v; loadedParts.insert(.todos) }
        if let v = s.tripPlaces { tripPlaces = v; loadedParts.insert(.tripPlaces) }
        if let v = s.links { links = v; loadedParts.insert(.links) }
        // Expenses and their splits publish together, or a split would point at
        // an expense that is not shown.
        if let v = s.expenses {
            expenses = v.items
            splits = v.splits
            loadedParts.insert(.expenses)
            // Links only alongside expenses (a link whose expense is not shown would
            // read as bank-only and double count); a failed link fetch keeps the last.
            if let marks = s.bankMarks {
                bankMarks = marks
                dismissedBankLinks = BankMatchDismissals.load(account: accountKey())
            }
            if let d = s.pairDismissals { pairDismissals = d }
        }
    }

    /// Who is signed in, for the device-local "Count separately" store. Tests replace it.
    @ObservationIgnored var accountKey: () -> String = { supabase.auth.currentUser?.id.uuidString ?? "signed-out" }

    // MARK: Bank links (read-only)

    /// The ONLY touch of that table in Horizon: a read. RLS returns her rows plus
    /// shared ones, and a refusal is 200 with zero rows, so nothing is filtered by `shared` here.
    private func fetchBankMarks() async -> [TripTxnLink]? {
        do {
            return try await supabase.from("fam_trip_txn_links")
                .select(TripTxnLink.selectColumns)
                .eq("trip_id", value: tripID)
                .order("txn_date", ascending: false)
                .order("id")
                .limit(TripsStore.rowLimit)
                .execute().value
        } catch {
            if !ActionErrors.isCancellation(error) { errorMessage = error.localizedDescription }
            return nil
        }
    }

    /// Read-only, like the links. Owner-only RLS; scoped to this trip by its loaded expense ids.
    private func fetchPairDismissals(for expenseIDs: [UUID]) async -> [TripPairDismissal]? {
        guard !expenseIDs.isEmpty else { return [] }
        do {
            return try await supabase.from("fam_trip_pair_dismissals")
                .select("person_id, expense_id, bread_txn_id")
                .in("expense_id", values: expenseIDs.map(\.uuidString))
                .order("expense_id").order("bread_txn_id")
                .limit(TripsStore.rowLimit)
                .execute().value
        } catch { return nil }
    }

    /// What this trip has spent, counting each purchase once (see `TripSpend`).
    var spend: TripSpend.Summary {
        // A full page of dismissals may be cut off: unknown, never "none".
        let pairs = pairDismissals.flatMap { $0.count >= TripsStore.rowLimit ? nil
            : Set($0.map { TripSpend.Pair(expense: $0.expenseID, txn: $0.txnID) }) }
        return TripSpend.summarize(expenses: expenses, links: bankMarks, dismissed: dismissedBankLinks,
                                   dismissedPairs: pairs, pageLimit: TripsStore.rowLimit)
    }

    /// "Count separately": stop merging this bank charge into its expense, on this device only.
    func dismissBankMatch(linkID: UUID) {
        BankMatchDismissals.add(linkID, account: accountKey())
        dismissedBankLinks.insert(linkID)
    }

    /// Undo every "Count separately" on this device for this trip's charges.
    func restoreBankMatches() {
        let mine = Set((bankMarks ?? []).map(\.id)).intersection(dismissedBankLinks)
        BankMatchDismissals.remove(mine, account: accountKey())
        dismissedBankLinks.subtract(mine)
    }

    /// How many bank charges are counted separately by "Count separately" (for the Undo button).
    var separatelyCountedCount: Int { Set((bankMarks ?? []).map(\.id)).intersection(dismissedBankLinks).count }

    // MARK: Links (attached to the event/trip)

    private func fetchLinks() async -> [EventLink]? {
        do {
            return try await supabase.from("tm_links")
                .select("id, trip_id, title, url, type")
                .eq("trip_id", value: tripID)
                .order("created_at", ascending: false)
                .limit(TripsStore.rowLimit)
                .execute().value
        } catch { return nil }
    }

    @discardableResult
    func addLink(title: String, url: String) async -> Bool {
        let cleanURL = url.trimmingCharacters(in: .whitespaces)
        guard !cleanURL.isEmpty else { return false }
        if appliedInDemo({ links.insert(EventLink(tripID: tripID, title: title.trimmingCharacters(in: .whitespaces), url: cleanURL), at: 0) }) { return true }
        struct NewLink: Encodable {
            let user_id: String; let trip_id: String
            let title: String; let url: String; let type: [String]
        }
        do {
            guard let uid = try? await supabase.auth.session.user.id else {
                ActionErrors.shared.report("Couldn't add the link: you're signed out. Sign in and try again.")
                return false
            }
            let payload = NewLink(user_id: uid.uuidString.lowercased(),
                                  trip_id: tripID.uuidString.lowercased(),
                                  title: title.trimmingCharacters(in: .whitespaces),
                                  url: cleanURL, type: ["event"])
            let saved: EventLink = try await supabase.from("tm_links")
                .insert(payload).select("id, trip_id, title, url, type").single().execute().value
            noteWrite()
            links.insert(saved, at: 0)
            return true
        } catch { failed("add the link", error); return false }
    }

    func deleteLink(_ link: EventLink) async {
        if appliedInDemo({ links.removeAll { $0.id == link.id } }) { return }
        do {
            let rows: [WrittenRow] = try await supabase.from("tm_links").delete()
                .eq("id", value: link.id).select("id").execute().value
            try WrittenRows.require(rows)
            noteWrite()
            links.removeAll { $0.id == link.id }
        } catch { failed("delete the link", error) }
    }

    // MARK: Trip places (multiple destinations)

    private func fetchTripPlaces() async -> [TripPlace]? {
        do {
            return try await supabase.from("fam_trip_places")
                .select().eq("trip_id", value: tripID).order("sort").limit(TripsStore.rowLimit).execute().value
        } catch { return nil }
    }

    /// Links a place to this trip (idempotent on the unique trip/place pair).
    @discardableResult
    func linkPlace(placeID: UUID, familyID: UUID) async -> Bool {
        guard !tripPlaces.contains(where: { $0.placeID == placeID }) else { return true }
        let row = TripPlace(tripID: tripID, placeID: placeID, familyID: familyID,
                            sort: (tripPlaces.map(\.sort).max() ?? -1) + 1)
        do {
            try await supabase.from("fam_trip_places").insert(row).execute()
            noteWrite()
            tripPlaces.append(row)
            return true
        } catch { failed("add the place", error); return false }
    }

    func unlinkPlace(_ tripPlace: TripPlace) async {
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_trip_places").delete()
                .eq("id", value: tripPlace.id).select("id").execute().value
            try WrittenRows.require(rows)
            noteWrite()
            tripPlaces.removeAll { $0.id == tripPlace.id }
        } catch { failed("remove the place", error) }
    }

    // MARK: To-dos (pre-trip checklist)

    private func fetchTodos() async -> [TripTodo]? {
        do {
            return try await supabase.from("fam_trip_todos")
                .select().eq("trip_id", value: tripID)
                .order("done").order("sort").order("created_at")
                .limit(TripsStore.rowLimit)
                .execute().value
        } catch { return nil }
    }

    @discardableResult
    func saveTodo(_ todo: TripTodo) async -> Bool {
        if appliedInDemo({
            if let i = todos.firstIndex(where: { $0.id == todo.id }) { todos[i] = todo }
            else { todos.append(todo) }
        }) { return true }
        do {
            try await supabase.from("fam_trip_todos").upsert(todo).execute()
            noteWrite()
            if let i = todos.firstIndex(where: { $0.id == todo.id }) { todos[i] = todo }
            else { todos.append(todo) }
            return true
        } catch { failed("save the to-do", error); return false }
    }

    /// Optimistic done toggle.
    func toggleTodo(_ todo: TripTodo) async {
        var updated = todo
        updated.done.toggle()
        noteWrite()
        if let i = todos.firstIndex(where: { $0.id == todo.id }) { todos[i] = updated }
        if appliedInDemo() { return }
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_trip_todos")
                .update(["done": updated.done]).eq("id", value: todo.id).select("id").execute().value
            try WrittenRows.require(rows)
        } catch {
            // The optimistic flip did not save: put it back unless something newer replaced it.
            if let i = todos.firstIndex(where: { $0.id == todo.id }), todos[i] == updated { todos[i] = todo }
            failed("update the to-do", error)
        }
    }

    func deleteTodo(_ todo: TripTodo) async {
        if appliedInDemo({ todos.removeAll { $0.id == todo.id } }) { return }
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_trip_todos").delete()
                .eq("id", value: todo.id).select("id").execute().value
            try WrittenRows.require(rows)
            noteWrite()
            todos.removeAll { $0.id == todo.id }
        } catch { failed("delete the to-do", error) }
    }

    // MARK: Shopping ↔ expenses (unified spending)

    /// Items still to buy (not yet purchased) — the shopping list view.
    var shoppingItems: [Expense] { expenses.filter { !$0.isPurchased } }
    /// Purchased items — the expense ledger view.
    var purchasedExpenses: [Expense] { expenses.filter(\.isPurchased) }

    var shoppingToBuyCount: Int { shoppingItems.count }
    /// Estimated cost of everything still to buy (projected spend).
    var shoppingProjected: Double { shoppingItems.reduce(0) { $0 + $1.amount } }

    /// Quick toggle from the shopping list — mark purchased (defaulting the payer,
    /// since Stephanie is almost always the payer) or back to to-buy.
    func togglePurchased(_ e: Expense, defaultPayer: UUID?) async {
        var updated = e
        if e.isPurchased {
            updated.status = .notPurchased
        } else {
            updated.status = .purchased
            if updated.paidBy == nil { updated.paidBy = defaultPayer }
            if updated.spentOn == nil { updated.spentOn = Date() }
        }
        noteWrite()
        if let idx = expenses.firstIndex(where: { $0.id == e.id }) { expenses[idx] = updated }
        if appliedInDemo() { return }
        do {
            let rows: [IDRow] = try await supabase.from("fam_trip_expenses")
                .upsert(updated).select("id").execute().value
            try requireRows(rows)
        } catch {
            // Put the row back the way it was: the optimistic flip did not save.
            if let idx = expenses.firstIndex(where: { $0.id == e.id }), expenses[idx] == updated {
                expenses[idx] = e
            }
            failed(e.isPurchased ? "move it back to shopping" : "mark it bought", error)
        }
    }

    private func fetchReservations() async -> [Reservation]? {
        do {
            return try await supabase.from("fam_reservations")
                .select().eq("trip_id", value: tripID)
                .order("sort").order("start_at", ascending: true, nullsFirst: false)
                .limit(TripsStore.rowLimit)
                .execute().value
        } catch {
            if !ActionErrors.isCancellation(error) { errorMessage = error.localizedDescription }
            return nil
        }
    }

    private func fetchItinerary() async -> [ItineraryDay]? {
        do {
            return try await supabase.from("fam_trip_itinerary")
                .select().eq("trip_id", value: tripID)
                .order("day_date").limit(TripsStore.rowLimit).execute().value
        } catch {
            return nil
        }
    }

    // MARK: Reservations

    /// True when the reservation row itself saved, so its editor may close. The
    /// itinerary mirror that follows reports its own failure.
    @discardableResult
    func saveReservation(_ r: Reservation) async -> Bool {
        // Demo: the booking only; its check-in / check-out rows aren't mirrored.
        if appliedInDemo({
            if let i = reservations.firstIndex(where: { $0.id == r.id }) { reservations[i] = r }
            else { reservations.append(r) }
        }) { return true }
        do {
            try await supabase.from("fam_reservations").upsert(r).execute()
        } catch {
            failed("save the reservation", error)
            return false
        }
        await syncReservationToItinerary(r)   // mirrors check-in/out; reloads
        return true
    }

    /// The expense category that best matches a reservation type.
    private func expenseCategory(for type: ReservationType) -> String {
        switch type {
        case .flight:                       return ExpenseCategory.flights.rawValue
        case .lodging:                      return ExpenseCategory.lodging.rawValue
        case .car, .rail, .ferry:           return ExpenseCategory.transport.rawValue
        case .dining:                       return ExpenseCategory.food.rawValue
        case .activity, .themepark, .event: return ExpenseCategory.activities.rawValue
        case .other:                        return ExpenseCategory.other.rawValue
        }
    }

    /// Shared plumbing for the reservation/activity "mirror expense": upserts the
    /// linked expense (reusing the existing row so it's idempotent) when `present`,
    /// else removes it. `configure` fills in the type-specific fields.
    private func syncLinkedExpense(matching: (Expense) -> Bool, present: Bool,
                                   configure: (inout Expense) -> Void) async {
        let existing = expenses.first(where: matching)
        if appliedInDemo({
            if present {
                var e = existing ?? Expense(tripID: tripID, loggedBy: currentMember?.id, status: .purchased)
                e.status = .purchased
                configure(&e)
                if let i = expenses.firstIndex(where: { $0.id == e.id }) { expenses[i] = e }
                else { expenses.append(e) }
            } else if let existing {
                expenses.removeAll { $0.id == existing.id }
                mirrorExpenseDeleted(existing.id)
            }
        }) { return }
        do {
            if present {
                var e = existing ?? Expense(tripID: tripID, loggedBy: currentMember?.id, status: .purchased)
                e.status = .purchased
                configure(&e)
                let rows: [IDRow] = try await supabase.from("fam_trip_expenses")
                    .upsert(e).select("id").execute().value
                try requireRows(rows)
            } else if let existing {
                let rows: [IDRow] = try await supabase.from("fam_trip_expenses")
                    .delete().eq("id", value: existing.id).select("id").execute().value
                try requireRows(rows)
            } else {
                return   // nothing to do
            }
            await load(joining: false)
        } catch { failed("update the linked expense", error) }
    }

    /// Keeps a reservation's cost mirrored into the expense ledger. When `log` is
    /// on and the reservation has a cost, upserts a linked expense (category from
    /// type); otherwise removes any existing linked expense. Idempotent via
    /// `reservation_id`; the date follows the reservation on each edit. The booking keeps its
    /// address: `purchasedFrom` is a store name, never an address.
    func syncReservationExpense(_ r: Reservation, log: Bool, payer: UUID?) async {
        await syncLinkedExpense(matching: { $0.reservationID == r.id },
                                present: log && (r.costDollars ?? 0) > 0) { e in
            e.reservationID = r.id
            e.category = expenseCategory(for: r.type)
            e.description = r.title
            e.amount = r.costDollars ?? 0
            e.spentOn = r.startAt ?? e.spentOn ?? Date()
            if e.paidBy == nil { e.paidBy = payer }
            if e.loggedBy == nil { e.loggedBy = payer }
        }
    }

    func deleteReservation(_ r: Reservation) async {
        if appliedInDemo({
            reservations.removeAll { $0.id == r.id }
            for i in itinerary.indices { itinerary[i].activities.removeAll { $0.reservationID == r.id } }
        }) { return }
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_reservations").delete()
                .eq("id", value: r.id).select("id").execute().value
            try WrittenRows.require(rows)
            // Clear its auto-added itinerary entries (treat as a reservation with
            // no dates), which also reloads.
            var cleared = r; cleared.startAt = nil; cleared.endAt = nil
            await syncReservationToItinerary(cleared)
        } catch { failed("delete the reservation", error) }
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm a"
        return f
    }()

    /// Mirrors a reservation's start/end datetimes into the itinerary as
    /// check-in / check-out activities. Idempotent: activities are keyed by the
    /// reservation id, so editing a reservation updates (not duplicates) them,
    /// and clearing its dates removes them. Days emptied by removal are deleted.
    func syncReservationToItinerary(_ r: Reservation) async {
        await withItineraryLock { await syncReservationToItineraryLocked(r) }
    }

    private func syncReservationToItineraryLocked(_ r: Reservation) async {
        // Rebuilds whole day rows, so it starts from the server's rows, never from a copy that
        // may predate an activity added on the trip page or another device.
        guard let fresh = await freshItinerary() else {
            failed("update the itinerary", URLError(.cannotLoadFromNetwork))
            return
        }
        noteWrite()
        itinerary = fresh
        let cal = Calendar.current
        var desired: [(date: Date, activity: ItineraryActivity)] = []
        if let start = r.startAt {
            desired.append((cal.startOfDay(for: start),
                ItineraryActivity(time: BookingTime.hasTime(start) ? Self.clockFormatter.string(from: start) : nil,
                                  title: "\(r.type.startLabel): \(r.title)",
                                  locationName: r.address?.nilIfBlank,
                                  reservationID: r.id)))
        }
        if let end = r.endAt {
            desired.append((cal.startOfDay(for: end),
                ItineraryActivity(time: BookingTime.hasTime(end) ? Self.clockFormatter.string(from: end) : nil,
                                  title: "\(r.type.endLabel): \(r.title)",
                                  locationName: r.address?.nilIfBlank,
                                  reservationID: r.id)))
        }

        var days = itinerary
        // The rows being replaced may hold keys another app wrote: carry them to the new ones.
        let replaced = days.sorted { $0.dayDate < $1.dayDate }
            .flatMap(\.activities).filter { $0.reservationID == r.id }
        let carried = ItineraryEdit.carryingExtra(from: replaced, to: desired.map(\.activity))
        for i in desired.indices { desired[i].activity = carried[i] }
        let hadReservation = Set(days.filter { $0.activities.contains { $0.reservationID == r.id } }.map(\.id))
        for i in days.indices { days[i].activities.removeAll { $0.reservationID == r.id } }

        var touched = Set<UUID>()
        for item in desired {
            if let idx = days.firstIndex(where: { cal.isDate($0.dayDate, inSameDayAs: item.date) }) {
                days[idx].activities.append(item.activity)
                touched.insert(days[idx].id)
            } else {
                let newDay = ItineraryDay(tripID: tripID, dayDate: item.date, activities: [item.activity])
                days.append(newDay)
                touched.insert(newDay.id)
            }
        }

        // Persist days we added to, plus days we removed from that still have
        // other activities; delete days left empty by the removal.
        let toUpsert = days.filter { touched.contains($0.id) || (hadReservation.contains($0.id) && !$0.activities.isEmpty) }
        let toDelete = days.filter { hadReservation.contains($0.id) && $0.activities.isEmpty && !touched.contains($0.id) }
        guard !toUpsert.isEmpty || !toDelete.isEmpty else { await load(joining: false); return }
        do {
            if !toUpsert.isEmpty { try await supabase.from("fam_trip_itinerary").upsert(toUpsert).execute() }
            for day in toDelete { try await supabase.from("fam_trip_itinerary").delete().eq("id", value: day.id).execute() }
        } catch { failed("update the itinerary", error) }
        await load(joining: false)
    }

    var reservationsByType: [(type: ReservationType, items: [Reservation])] {
        ReservationType.allCases.compactMap { type in
            let items = reservations.filter { $0.type == type }
            return items.isEmpty ? nil : (type, items)
        }
    }

    // MARK: Itinerary

    func saveDay(_ day: ItineraryDay) async {
        do {
            try await supabase.from("fam_trip_itinerary").upsert(day).execute()
            await load(joining: false)
        } catch { failed("save the day", error) }
    }

    func deleteDay(_ day: ItineraryDay) async {
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_trip_itinerary").delete()
                .eq("id", value: day.id).select("id").execute().value
            try WrittenRows.require(rows)
            noteWrite()
            itinerary.removeAll { $0.id == day.id }
        } catch { failed("delete the day", error) }
    }

    /// Every activity grouped by calendar day and sorted by time — the timeline
    /// display model. Merges duplicate day rows for the same date into one group.
    var itineraryTimeline: [ItineraryDayGroup] {
        ItineraryDisplay.timeline(days: itinerary)
    }

    /// Persists a manual reorder for a day: moves the dragged activities to sit
    /// just before `target`, assigns explicit sort indices, and consolidates the
    /// date's activities into a single row.
    func reorderDay(date: Date, moving draggedIDs: [String], before target: UUID) async {
        await withItineraryLock { await reorderDayLocked(date: date, moving: draggedIDs, before: target) }
    }

    private func reorderDayLocked(date: Date, moving draggedIDs: [String], before target: UUID) async {
        let cal = Calendar.current
        guard let group = itineraryTimeline.first(where: { cal.isDate($0.date, inSameDayAs: date) }) else { return }
        var ordered = group.entries.map(\.activity)
        let dragged = Set(draggedIDs)
        let moving = ordered.filter { dragged.contains($0.id.uuidString) }
        guard !moving.isEmpty, !moving.contains(where: { $0.id == target }) else { return }
        ordered.removeAll { dragged.contains($0.id.uuidString) }
        if let idx = ordered.firstIndex(where: { $0.id == target }) {
            ordered.insert(contentsOf: moving, at: idx)
        } else {
            ordered.append(contentsOf: moving)
        }
        for i in ordered.indices { ordered[i].sort = i }
        await consolidate(date: date, activities: ordered)
    }

    /// Writes all of a date's activities into a single day row and removes any
    /// duplicate rows for that date.
    private func consolidate(date: Date, activities: [ItineraryActivity]) async {
        let cal = Calendar.current
        let rows = itinerary.filter { cal.isDate($0.dayDate, inSameDayAs: date) }
        let day = ItineraryDay(id: rows.first?.id ?? UUID(), tripID: tripID,
                               dayDate: cal.startOfDay(for: date), activities: activities)
        if appliedInDemo({
            itinerary.removeAll { cal.isDate($0.dayDate, inSameDayAs: date) }
            itinerary.append(day)
            itinerary.sort { $0.dayDate < $1.dayDate }
        }) { return }
        do {
            try await supabase.from("fam_trip_itinerary").upsert(day).execute()
            for extra in rows.dropFirst() {
                try await supabase.from("fam_trip_itinerary").delete().eq("id", value: extra.id).execute()
            }
        } catch { failed("reorder the day", error) }
        await load(joining: false)
    }

    var hasItinerary: Bool { itinerary.contains { !$0.activities.isEmpty } }

    /// Adds or updates a single activity, placing it on `date`'s day (creating the
    /// day row if needed, reusing an existing one otherwise — so we never spawn
    /// duplicate day rows). If the activity moved to a new date, it's removed from
    /// its old row (deleting that row if it's now empty).
    @discardableResult
    func upsertActivity(_ activity: ItineraryActivity, onDate date: Date, fromDayID: UUID?) async -> Bool {
        await withItineraryLock { await upsertActivityLocked(activity, onDate: date) }
    }

    /// Sets (or, with nil, flips) one activity's `done` where it stands: same row, same position, every other key kept
    /// (an in-place edit, unlike `upsertActivity`, which re-appends). Writes only that day row.
    @discardableResult
    func setActivityDone(id: UUID, done: Bool?) async -> Bool {
        await withItineraryLock { () -> Bool in
            guard let change = ItineraryEdit.settingDone(in: itinerary, activityID: id, done: done) else { return true }
            return await persist(days: change.days, affected: change.affected)
        }
    }

    private func upsertActivityLocked(_ activity: ItineraryActivity, onDate date: Date) async -> Bool {
        let cal = Calendar.current
        var days = itinerary
        var affected = Set<UUID>()

        // Remove this activity from EVERY row it currently appears in. A single
        // date can span multiple day rows; the old code only updated the first
        // row for the date, so editing an item that lived in a later row appended
        // a duplicate (both then rendered with the new time under one id, and
        // deleting the copy left the stale original behind).
        for i in days.indices where days[i].activities.contains(where: { $0.id == activity.id }) {
            days[i].activities.removeAll { $0.id == activity.id }
            affected.insert(days[i].id)
        }

        // Place it on the target date — reuse the first existing row for that
        // date, else create one.
        if let i = days.firstIndex(where: { cal.isDate($0.dayDate, inSameDayAs: date) }) {
            days[i].activities.append(activity)
            affected.insert(days[i].id)
        } else {
            let day = ItineraryDay(tripID: tripID, dayDate: cal.startOfDay(for: date), activities: [activity])
            days.append(day)
            affected.insert(day.id)
        }
        return await persist(days: days, affected: affected)
    }

    @discardableResult
    func deleteActivity(id: UUID, fromDayID: UUID) async -> Bool {
        await withItineraryLock { await deleteActivityLocked(id: id, fromDayID: fromDayID) }
    }

    private func deleteActivityLocked(id: UUID, fromDayID: UUID) async -> Bool {
        guard let i = itinerary.firstIndex(where: { $0.id == fromDayID }) else { return true }
        // Remove any expense mirrored from this activity's cost. The activity is
        // removed either way (the itinerary is not expense-gated); if the expense
        // delete is refused (someone else logged it, horizon#7) or fails, say so,
        // so a cost row left behind in the ledger is not a surprise.
        if let linked = expenses.first(where: { $0.activityID == id }),
           !appliedInDemo({
               expenses.removeAll { $0.id == linked.id }
               mirrorExpenseDeleted(linked.id)
           }) {
            do {
                let rows: [IDRow] = try await supabase.from("fam_trip_expenses")
                    .delete().eq("id", value: linked.id).select("id").execute().value
                try requireRows(rows)
            } catch {
                failed("remove its expense (the activity is still removed)", error)
            }
        }
        var days = itinerary
        days[i].activities.removeAll { $0.id == id }
        return await persist(days: days, affected: [days[i].id])
    }

    /// Mirrors an itinerary activity's cost into the expense ledger (category
    /// Activities). Upserts a linked expense when a cost is set, removes it
    /// otherwise. Idempotent via `activity_id`. Never copies the location into `purchasedFrom`.
    func syncActivityExpense(_ activity: ItineraryActivity, onDate date: Date, payer: UUID?) async {
        await syncLinkedExpense(matching: { $0.activityID == activity.id },
                                present: (activity.costDollars ?? 0) > 0) { e in
            e.activityID = activity.id
            e.category = ExpenseCategory.activities.rawValue
            e.description = activity.title
            e.amount = activity.costDollars ?? 0
            e.spentOn = date
            if e.paidBy == nil { e.paidBy = payer }
            if e.loggedBy == nil { e.loggedBy = payer }
        }
    }

    /// Upserts affected non-empty day rows, deletes emptied ones, then reloads.
    private func persist(days: [ItineraryDay], affected: Set<UUID>) async -> Bool {
        let upserts = days.filter { affected.contains($0.id) && !$0.activities.isEmpty }
        let deletes = days.filter { affected.contains($0.id) && $0.activities.isEmpty }
        if appliedInDemo({ itinerary = days.filter { !(affected.contains($0.id) && $0.activities.isEmpty) } }) { return true }
        do {
            if !upserts.isEmpty { try await supabase.from("fam_trip_itinerary").upsert(upserts).execute() }
            for d in deletes { try await supabase.from("fam_trip_itinerary").delete().eq("id", value: d.id).execute() }
        } catch {
            failed("update the itinerary", error)
            await load(joining: false)
            return false
        }
        // Show the write at once, so the next itinerary write starts from it even if the reload
        // below is slow or publishes nothing.
        noteWrite()
        itinerary = days.filter { !(affected.contains($0.id) && $0.activities.isEmpty) }
        await load(joining: false)
        return true
    }

    // MARK: Packing

    private func fetchPacking() async -> [PackingItem]? {
        do {
            return try await supabase.from("fam_trip_packing")
                .select().eq("trip_id", value: tripID).order("item").limit(TripsStore.rowLimit).execute().value
        } catch { return nil }
    }

    /// Saves ONE row. Renaming or reassigning one copy of an "Each person" line takes it out of the
    /// line, here and on the server; `setPackingLine` edits the whole line.
    ///
    /// A row that is already on the list is UPDATED, and only the fields that differ from `original`
    /// (default: the row on screen) are sent. A whole-row write would put back a tick somebody else
    /// changed since this copy was read.
    @discardableResult
    func savePacking(_ item: PackingItem, from original: PackingItem? = nil) async -> Bool {
        if let current = packing.first(where: { $0.id == item.id }) {
            return await updatePacking(PackingPatch(from: original ?? current, to: item), on: current)
        }
        // Only a row that is new gets an Orbit task.
        if appliedInDemo({ packing.append(item) }) { return true }
        do {
            let saved = try await PackingWrites.save([item], upsert: true).first ?? item
            // Optimistic local update — no full trip reload (that took seconds and
            // left the save sheet hanging, inviting duplicate taps).
            noteWrite()
            if let i = packing.firstIndex(where: { $0.id == item.id }) { packing[i] = saved }
            else { packing.append(saved) }
            requestPackingTasks(for: [item.id])
            return true
        } catch { failed("save the packing item", error); return false }
    }

    private func updatePacking(_ patch: PackingPatch, on current: PackingItem) async -> Bool {
        guard !patch.isEmpty else { return true }
        func put(_ row: PackingItem) {
            if let i = packing.firstIndex(where: { $0.id == row.id }) { packing[i] = row }
        }
        if appliedInDemo({ put(PackingModel.detachedIfChanged(patch.applied(to: current), from: current)) }) { return true }
        do {
            let rows: [PackingItem] = try await supabase.from("fam_trip_packing")
                .update(patch).eq("id", value: current.id).select().execute().value
            try WrittenRows.require(rows)
            noteWrite()
            // The server's row: it carries the tick and the line link as they are now.
            put(rows[0])
            return true
        } catch { failed("save the packing item", error); return false }
    }

    /// Adds a NEW item: one Shared row, one person's row, or linked copies for each person, in a
    /// single insert so half a line can never be left behind.
    @discardableResult
    func addPackingLine(item: String, category: String?, quantity: Int = 1, for audience: PackAudience) async -> Bool {
        let rows = PackingModel.newRows(tripID: tripID, item: item, category: category, quantity: quantity, for: audience)
        guard !rows.isEmpty else { return false }
        if appliedInDemo({ packing += rows }) { return true }
        do {
            let saved = try await PackingWrites.save(rows)
            noteWrite()
            packing += saved
            requestPackingTasks(for: saved.map(\.id))
            return true
        } catch { failed("save the packing item", error); return false }
    }

    private struct PackingLineParams: Encodable {
        let ids: [UUID], audience: PackAudience, item: String, category: String?, quantity: Int
        enum CodingKeys: String, CodingKey { case p_ids, p_scope, p_members, p_item, p_category, p_quantity }
        // Every parameter is always sent: PostgREST picks the function by the names it receives.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(ids, forKey: .p_ids)
            try c.encode(audience.scope, forKey: .p_scope)
            try c.encode(audience.members, forKey: .p_members)
            try c.encode(item, forKey: .p_item)
            try c.encode(category, forKey: .p_category)
            try c.encode(quantity, forKey: .p_quantity)
        }
    }

    /// Rewrites a whole line, or merges several rows into one: who packs it, name, category, quantity.
    /// The server does it in one transaction, Orbit tasks included (`fam_horizon_packing_set`), and
    /// answers with the line's rows. Needs family migration 20261227190000.
    @discardableResult
    func setPackingLine(ids: [UUID], item: String, category: String?, quantity: Int,
                        for audience: PackAudience) async -> Bool {
        guard !ids.isEmpty else { return false }
        // Always every row of the line, so the server never works from one copy.
        let ids = PackingModel.allLineIDs(containing: ids, in: packing)
        if appliedInDemo({
            packing = PackingModel.settingLine(ids: ids, item: item, category: category, quantity: quantity,
                                               for: audience, in: packing, tripID: tripID)
        }) { return true }
        do {
            let rows: [PackingItem] = try await supabase
                .rpc("fam_horizon_packing_set", params: PackingLineParams(
                    ids: ids, audience: audience, item: item, category: category, quantity: quantity))
                .execute().value
            noteWrite()
            let replaced = Set(ids).union(rows.map(\.id))
            packing = packing.filter { !replaced.contains($0.id) } + rows
            return true
        } catch {
            failed("update the packing item", PackingWrites.readable(error))
            return false
        }
    }

    /// Puts a traveller who joined later on every Each person line they are missing from: linked
    /// copies, in one insert.
    @discardableResult
    func addToEachLines(_ memberID: UUID) async -> Bool {
        let rows = PackingModel.joiningRows(memberID, in: packing, tripID: tripID)
        guard !rows.isEmpty else { return true }
        if appliedInDemo({ packing += rows }) { return true }
        do {
            let saved = try await PackingWrites.save(rows)
            noteWrite()
            packing += saved
            requestPackingTasks(for: saved.map(\.id))
            return true
        } catch { failed("add the packing items", error); return false }
    }

    /// Moves every copy of a line to a category (nil clears it), in one request.
    @discardableResult
    func setLineCategory(ids: [UUID], to category: String?) async -> Bool {
        guard !ids.isEmpty else { return false }
        func apply() {
            for i in packing.indices where ids.contains(packing[i].id) { packing[i].category = category }
        }
        if appliedInDemo(apply) { return true }
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_trip_packing")
                .update(["category": category]).in("id", values: ids).select("id").execute().value
            try WrittenRows.require(rows)
            noteWrite()
            apply()
            return true
        } catch { failed("update the packing item", error); return false }
    }

    private struct PackingIDsParams: Encodable { let p_ids: [UUID] }

    /// Deletes these rows (one copy, or every copy of a line) together with their Orbit tasks.
    @discardableResult
    func deletePackingLine(ids: [UUID]) async -> Bool {
        guard !ids.isEmpty else { return false }
        if appliedInDemo({ packing.removeAll { ids.contains($0.id) } }) { return true }
        do {
            do {
                try await supabase.rpc("fam_horizon_packing_delete", params: PackingIDsParams(p_ids: ids)).execute()
            } catch where PackingWrites.isMissingSchema(error) {
                // Before the migration: the rows only, as `deletePacking` does.
                let rows: [WrittenRow] = try await supabase.from("fam_trip_packing").delete()
                    .in("id", values: ids).select("id").execute().value
                try WrittenRows.require(rows)
            }
            noteWrite()
            packing.removeAll { ids.contains($0.id) }
            return true
        } catch { failed("delete the packing item", PackingWrites.readable(error)); return false }
    }

    private struct PackingTaskParams: Encodable { let p_ids: [UUID] }
    private struct PackingTaskResult: Decodable { let id: UUID; let status: String }
    private static let log = Logger(subsystem: "com.stephanieraymos.horizon", category: "packing-tasks")

    /// Asks the server to create the Orbit task for newly inserted packing rows
    /// (`fam_horizon_packing_create_tasks`, family migration 20261207070000).
    /// Deliberately NOT an insert trigger — see CLAUDE.md "Packing rows → Orbit
    /// tasks". Fire-and-forget: a failure (including the RPC not existing yet) is
    /// only logged, because the server's 5-minute sweep creates any task this
    /// call missed. Never blocks or fails the save.
    /// `notify: false` when the rows belong to another trip than this store's, so
    /// the notice never appears on a list that did not get the items.
    private func requestPackingTasks(for ids: [UUID], notify: Bool = true) {
        guard !ids.isEmpty else { return }
        Task {
            var statuses: [String] = []
            for start in stride(from: 0, to: ids.count, by: 500) {
                let chunk = Array(ids[start..<min(start + 500, ids.count)])
                do {
                    let rows: [PackingTaskResult] = try await supabase
                        .rpc("fam_horizon_packing_create_tasks", params: PackingTaskParams(p_ids: chunk))
                        .execute().value
                    statuses += rows.map(\.status)
                } catch {
                    Self.log.error("packing task RPC failed (\(chunk.count) rows): \(error.localizedDescription, privacy: .public)")
                }
            }
            guard notify else { return }
            if statuses.contains("family_list_missing") {
                showPackingTaskNotice("These items aren't in Orbit yet: there's no shared family Packing list. Create a list named Packing and share it with the family.")
            } else if statuses.contains("family_list_ambiguous") {
                showPackingTaskNotice("These items aren't in Orbit yet: more than one shared list is named Packing. Keep one.")
            }
        }
    }

    private func showPackingTaskNotice(_ text: String) {
        guard !didShowPackingTaskNotice else { return }
        didShowPackingTaskNotice = true
        packingTaskNotice = text
    }

    private struct PackingCheckParams: Encodable { let p_packing_id: UUID; let p_checked: Bool }

    /// Optimistic check toggle — flips locally, then persists. The server function (live since
    /// Carousel's) also finishes or reopens the linked Orbit task, so an untick here reaches the
    /// person's own list. It refuses a repeating task; that row is then patched directly, as before.
    func togglePacking(_ item: PackingItem) async {
        var updated = item
        updated.checked.toggle()
        // Shown at once; the database stamps the same thing.
        updated.checkedBy = updated.checked ? currentMember?.id : nil
        updated.checkedAt = updated.checked ? Date() : nil
        noteWrite()
        if let idx = packing.firstIndex(where: { $0.id == item.id }) { packing[idx] = updated }
        if appliedInDemo() { return }
        do {
            do {
                try await supabase.rpc("fam_carousel_set_packing_checked",
                                       params: PackingCheckParams(p_packing_id: item.id, p_checked: updated.checked)).execute()
            } catch let error as PostgrestError where error.message == "recurring_task" {
                let rows: [WrittenRow] = try await supabase.from("fam_trip_packing")
                    .update(["checked": updated.checked]).eq("id", value: item.id).select("id").execute().value
                try WrittenRows.require(rows)
            }
            // Again: a load that started while the request was in flight may hold the old tick.
            noteWrite()
        } catch {
            // The optimistic flip did not save: put it back unless something newer replaced it.
            if let idx = packing.firstIndex(where: { $0.id == item.id }), packing[idx] == updated { packing[idx] = item }
            failed("update the packing item", error)
        }
    }

    func deletePacking(_ item: PackingItem) async {
        if appliedInDemo({ packing.removeAll { $0.id == item.id } }) { return }
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_trip_packing").delete()
                .eq("id", value: item.id).select("id").execute().value
            try WrittenRows.require(rows)
            noteWrite()
            packing.removeAll { $0.id == item.id }
        } catch { failed("delete the packing item", error) }
    }

    /// Applies a template to this trip: one row per Shared item, a linked copy for each member in
    /// `memberIDs` per Each person item, skipping what is already on the list (case-insensitive name
    /// match). Returns the number of rows added, or nil when the insert failed.
    @discardableResult
    func applyTemplate(items templateItems: [PackingTemplateItem], to memberIDs: [UUID]) async -> Int? {
        let rows = PackingModel.templateRows(templateItems, for: memberIDs, existing: packing, tripID: tripID)
        guard !rows.isEmpty else { return 0 }
        if appliedInDemo({ packing += rows }) { return rows.count }
        do {
            try await PackingWrites.save(rows)
            requestPackingTasks(for: rows.map(\.id))
            await load(joining: false)
            return rows.count
        } catch { failed("add the template items", error); return nil }
    }

    // MARK: Expenses + splits

    private func fetchExpenses() async -> [Expense]? {
        do {
            return try await supabase.from("fam_trip_expenses")
                .select().eq("trip_id", value: tripID).order("logged_at", ascending: false).limit(TripsStore.rowLimit).execute().value
        } catch {
            if !ActionErrors.isCancellation(error) { errorMessage = error.localizedDescription }
            return nil
        }
    }

    private func fetchSplits(for expenseIDs: [UUID]) async -> [ExpenseSplit]? {
        guard !expenseIDs.isEmpty else { return [] }
        do {
            return try await supabase.from("fam_expense_splits")
                .select().in("expense_id", values: expenseIDs.map(\.uuidString)).order("expense_id").order("id").limit(5000).execute().value
        } catch { return nil }
    }

    /// Saves an expense and replaces its splits atomically enough for a family app
    /// (upsert expense, delete old splits, insert new ones), then reloads.
    ///
    /// Splits are admin-write (horizon#7): the split delete+insert runs only for an
    /// admin or when the splits actually changed, so a non-admin saving their own
    /// item never touches `fam_expense_splits`.
    @discardableResult
    func saveExpense(_ expense: Expense, splits newSplits: [ExpenseSplit]) async -> Bool {
        let oldSplits = splits(for: expense)
        let rewriteSplits = TripExpensePermission.shouldRewriteSplits(
            old: oldSplits, new: newSplits, isAdmin: currentMember?.isAdmin ?? false)
        if appliedInDemo({
            if let i = expenses.firstIndex(where: { $0.id == expense.id }) { expenses[i] = expense }
            else { expenses.append(expense) }
            if rewriteSplits {
                splits.removeAll { $0.expenseID == expense.id }
                splits.append(contentsOf: newSplits)
            }
        }) { return true }
        do {
            let rows: [IDRow] = try await supabase.from("fam_trip_expenses")
                .upsert(expense).select("id").execute().value
            try requireRows(rows)
            // Optimistic local update instead of a full trip reload. The expense
            // itself saved, so show it even if the split rewrite below fails.
            noteWrite()
            if let i = expenses.firstIndex(where: { $0.id == expense.id }) { expenses[i] = expense }
            else { expenses.append(expense) }
        } catch {
            failed("save the item", error)
            return false
        }
        guard rewriteSplits else { return true }
        do {
            try await supabase.from("fam_expense_splits").delete().eq("expense_id", value: expense.id).execute()
            if !newSplits.isEmpty {
                try await supabase.from("fam_expense_splits").insert(newSplits).execute()
            }
            splits.removeAll { $0.expenseID == expense.id }
            splits.append(contentsOf: newSplits)
            return true
        } catch {
            failed("save the split (the item itself saved)", error)
            return false
        }
    }

    /// Deletes only when the server confirms the row went; an RLS refusal (someone
    /// else's item) answers with no rows, and the row stays on screen.
    @discardableResult
    func deleteExpense(_ expense: Expense) async -> Bool {
        if appliedInDemo({
            expenses.removeAll { $0.id == expense.id }
            splits.removeAll { $0.expenseID == expense.id }
            mirrorExpenseDeleted(expense.id)
        }) { return true }
        do {
            let rows: [IDRow] = try await supabase.from("fam_trip_expenses")
                .delete().eq("id", value: expense.id).select("id").execute().value
            try requireRows(rows)
            noteWrite()
            expenses.removeAll { $0.id == expense.id }
            splits.removeAll { $0.expenseID == expense.id }
            // The server nulls the link's expense_id (ON DELETE SET NULL): mirror it,
            // so the charge counts as bank-only now instead of vanishing until a reload.
            mirrorExpenseDeleted(expense.id)
            return true
        } catch {
            failed("delete the item", error)
            return false
        }
    }

    /// Internal so tests can check it without a server.
    func mirrorExpenseDeleted(_ id: UUID) {
        guard var marks = bankMarks else { return }
        for i in marks.indices where marks[i].expenseID == id { marks[i].expenseID = nil }
        bankMarks = marks
    }

    func splits(for expense: Expense) -> [ExpenseSplit] {
        splits.filter { $0.expenseID == expense.id }
    }

    // MARK: Documents

    private func fetchDocuments() async -> [TripDocument]? {
        do {
            return try await supabase.from("fam_trip_documents")
                .select().eq("trip_id", value: tripID).order("created_at", ascending: false).limit(TripsStore.rowLimit).execute().value
        } catch { return nil }
    }

    /// Uploads a file to the trip-docs bucket and records it. Path is
    /// <family_id>/<trip_id>/<uuid>.<ext> so Storage RLS scopes by family.
    func addDocument(familyID: UUID, data: Data, fileName: String, contentType: String,
                     kind: DocumentKind, reservationID: UUID? = nil, createdBy: UUID?) async {
        let ext = (fileName as NSString).pathExtension.isEmpty ? "dat" : (fileName as NSString).pathExtension
        let docID = UUID()
        // Lowercase to match the case-insensitive storage RLS on the family-id segment.
        let path = "\(familyID.uuidString.lowercased())/\(tripID.uuidString.lowercased())/\(docID.uuidString.lowercased()).\(ext)"
        do {
            try await StorageService.upload(path: path, data: data, contentType: contentType)
            var doc = TripDocument(id: docID, familyID: familyID, tripID: tripID, reservationID: reservationID,
                                   kind: kind, storagePath: path, fileName: fileName, contentType: contentType,
                                   title: fileName, createdBy: createdBy)
            doc.isSensitive = (kind == .passport)
            try await supabase.from("fam_trip_documents").insert(doc).execute()
            await load(joining: false)
        } catch { failed("add the document", error) }
    }

    /// Adds a link resource (no file upload).
    @discardableResult
    func addLink(familyID: UUID, url: String, title: String?, createdBy: UUID?) async -> Bool {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        let doc = TripDocument(familyID: familyID, tripID: tripID, kind: .link, url: normalized,
                               title: title?.nilIfBlank, createdBy: createdBy)
        if appliedInDemo({ documents.insert(doc, at: 0) }) { return true }
        do {
            try await supabase.from("fam_trip_documents").insert(doc).execute()
            await load(joining: false)
            return true
        } catch { failed("add the link", error); return false }
    }

    func deleteDocument(_ doc: TripDocument) async {
        if appliedInDemo({ documents.removeAll { $0.id == doc.id } }) { return }
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_trip_documents").delete()
                .eq("id", value: doc.id).select("id").execute().value
            try WrittenRows.require(rows)
            // The file goes only once the row has: a refused delete must not leave a
            // row pointing at a file that is gone.
            if let path = doc.storagePath { try? await StorageService.remove(path: path) }
            noteWrite()
            documents.removeAll { $0.id == doc.id }
        } catch { failed("delete the document", error) }
    }

    /// Files an existing document (a screenshot) under a booking: sets its `reservation_id`.
    /// Used by "Make this a booking" once the booking is saved. Reports its own failure.
    @discardableResult
    func attachDocument(_ doc: TripDocument, toReservation reservationID: UUID) async -> Bool {
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_trip_documents")
                .update(["reservation_id": reservationID.uuidString.lowercased()])
                .eq("id", value: doc.id).select("id").execute().value
            try WrittenRows.require(rows)
            noteWrite()
            if let i = documents.firstIndex(where: { $0.id == doc.id }) { documents[i].reservationID = reservationID }
            return true
        } catch { failed("attach the screenshot to the booking", error); return false }
    }

    /// Copies the reusable sub-items (packing, shopping list, itinerary) to a new
    /// trip — checks/statuses reset. Reservations & expenses are trip-specific and
    /// not copied.
    func copyReusableItems(to newTripID: UUID) async {
        let newPacking = PackingModel.duplicated(packing, to: newTripID)
        let newShopping = shoppingItems.map {
            Expense(tripID: newTripID, category: $0.category, description: $0.description,
                    amount: $0.amount, status: .notPurchased, tag: $0.tag, link: $0.link,
                    purchasedFrom: $0.purchasedFrom, notes: $0.notes)
        }
        let newDays = itinerary.map { day -> ItineraryDay in
            ItineraryDay(tripID: newTripID, dayDate: day.dayDate,
                         activities: day.activities.map { act in
                             var a = act; a.id = UUID(); a.done = false; return a
                         })
        }
        // These were `try?`, which reported a successful duplicate while copying
        // nothing — an RLS or decode failure left the new trip silently empty and
        // the user with no idea why. Surface it instead.
        do {
            if !newPacking.isEmpty {
                try await PackingWrites.save(newPacking)
                requestPackingTasks(for: newPacking.map(\.id), notify: false)
            }
            if !newShopping.isEmpty { try await supabase.from("fam_trip_expenses").insert(newShopping).execute() }
            if !newDays.isEmpty { try await supabase.from("fam_trip_itinerary").insert(newDays).execute() }
        } catch { failed("copy everything over", error) }
    }

    /// Actual spend — purchased items (bank amount where linked) plus bank-only charges.
    var tripTotal: Double { spend.spent }
    /// Actual + not-yet-purchased (projected) spend.
    var projectedTotal: Double { spend.projected }

    /// Splits belonging to purchased items (shopping items don't settle up).
    private var purchasedSplits: [ExpenseSplit] {
        let ids = Set(purchasedExpenses.map(\.id))
        return splits.filter { ids.contains($0.expenseID) }
    }

    /// Per-member owed totals across purchased splits.
    var perMemberTotals: [(memberID: UUID, amount: Double)] {
        Dictionary(grouping: purchasedSplits, by: \.memberID)
            .map { (memberID: $0.key, amount: $0.value.reduce(0) { $0 + $1.amount }) }
            .sorted { $0.amount > $1.amount }
    }

    /// Who-owes-whom: nets each member's paid vs. their split share, then greedily
    /// matches debtors to creditors into the fewest transfers.
    func settleUp() -> [(from: UUID, to: UUID, amount: Double)] {
        var paid: [UUID: Double] = [:]
        for e in purchasedExpenses { if let p = e.paidBy { paid[p, default: 0] += e.amount } }
        var owes: [UUID: Double] = [:]
        for s in purchasedSplits { owes[s.memberID, default: 0] += s.amount }

        let ids = Set(paid.keys).union(owes.keys)
        var creditors = ids.map { (id: $0, amt: (paid[$0] ?? 0) - (owes[$0] ?? 0)) }
            .filter { $0.amt > 0.01 }.sorted { $0.amt > $1.amt }
        var debtors = ids.map { (id: $0, amt: (owes[$0] ?? 0) - (paid[$0] ?? 0)) }
            .filter { $0.amt > 0.01 }.sorted { $0.amt > $1.amt }

        var transfers: [(from: UUID, to: UUID, amount: Double)] = []
        var ci = 0, di = 0
        while ci < creditors.count && di < debtors.count {
            let pay = min(creditors[ci].amt, debtors[di].amt)
            transfers.append((from: debtors[di].id, to: creditors[ci].id, amount: pay))
            creditors[ci].amt -= pay; debtors[di].amt -= pay
            if creditors[ci].amt < 0.01 { ci += 1 }
            if debtors[di].amt < 0.01 { di += 1 }
        }
        return transfers
    }
}
