import XCTest
import Supabase
import SupabaseSessionKit
@testable import Horizon

/// horizon#2: single-flight loads, freshness stamped only on success, account-change
/// resets, and user-action error reporting.
@MainActor
final class LoadReliabilityTests: XCTestCase {

    /// A flight whose session lookup never touches the live client.
    private func makeFlight(_ label: String,
                            uid: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!) -> LoadFlight {
        let flight = LoadFlight(label)
        flight.sessionKey = { LoadFlight.SessionKey(uid: uid, token: 1) }
        return flight
    }

    /// Work that takes long enough for a second caller to arrive while it runs.
    private static func slowWork(_ counter: Counter) -> @MainActor @Sendable () async throws -> Void {
        { counter.value += 1; try await Task.sleep(for: .milliseconds(100)) }
    }

    @MainActor final class Counter { var value = 0 }

    // MARK: LoadFlight

    func testConcurrentCallersShareOneRequest() async throws {
        let flight = makeFlight("load.test.join")
        let counter = Counter()
        PerfProbe.reset()
        let a = Task { try await flight.run(Self.slowWork(counter)) }
        let b = Task { try await flight.run(Self.slowWork(counter)) }
        try await a.value; try await b.value
        XCTAssertEqual(counter.value, 1, "the second caller joined the running flight")
        XCTAssertEqual(PerfProbe.count("load.test.join"), 1)
        XCTAssertEqual(PerfProbe.count("join.load.test.join"), 1)
        XCTAssertFalse(flight.isRunning, "a finished flight clears itself")
    }

    func testJoiningFalseAlwaysSends() async throws {
        let flight = makeFlight("load.test.nojoin")
        let counter = Counter()
        let a = Task { try await flight.run(Self.slowWork(counter)) }
        let b = Task { try await flight.run(joining: false, Self.slowWork(counter)) }
        try await a.value; try await b.value
        XCTAssertEqual(counter.value, 2, "pull-to-refresh never settles for a flight already running")
    }

    func testAWriteMeansTheNextLoadDoesNotJoinAnOlderFlight() async throws {
        let flight = makeFlight("load.test.write")
        let counter = Counter()
        let a = Task { try await flight.run(Self.slowWork(counter)) }
        await Task.yield()
        flight.noteWrite()
        let b = Task { try await flight.run(Self.slowWork(counter)) }
        try await a.value; try await b.value
        XCTAssertEqual(counter.value, 2)
    }

    func testAnotherAccountNeverJoins() async throws {
        let flight = makeFlight("load.test.account")
        let counter = Counter()
        let a = Task { try await flight.run(Self.slowWork(counter)) }
        await Task.yield()
        flight.sessionKey = { LoadFlight.SessionKey(uid: UUID(), token: 2) }
        let b = Task { try await flight.run(Self.slowWork(counter)) }
        try await a.value; try await b.value
        XCTAssertEqual(counter.value, 2)
    }

    func testEpochBumpStopsJoiningAndPublishing() async throws {
        let flight = makeFlight("load.test.epoch")
        let counter = Counter()
        let before = LoadEpoch.current
        let a = Task { try await flight.run(Self.slowWork(counter)) }
        await Task.yield()
        LoadEpoch.bump()
        XCTAssertFalse(LoadFlight.isCurrent(before), "a load begun before sign-out must not publish")
        let b = Task { try await flight.run(Self.slowWork(counter)) }
        try await a.value; try await b.value
        XCTAssertEqual(counter.value, 2)
    }

    func testCancelCancelsTheRunningFlight() async {
        let flight = makeFlight("load.test.cancel")
        let caller = Task { @MainActor in
            try await flight.run { try await Task.sleep(for: .seconds(5)) }
        }
        await Task.yield(); await Task.yield()
        XCTAssertTrue(flight.isRunning)
        flight.cancel()
        XCTAssertFalse(flight.isRunning)
        do { try await caller.value; XCTFail("expected cancellation") }
        catch { XCTAssertTrue(ActionErrors.isCancellation(error)) }
    }

    // MARK: LoadFreshness

    func testFreshnessIsStampedOnlyBySuccessAndDiesWithTheEpoch() {
        var freshness = LoadFreshness()
        XCTAssertFalse(freshness.isFresh(maxAge: 60), "never loaded")
        let now = Date()
        freshness.markLoaded(at: now)
        XCTAssertTrue(freshness.isFresh(maxAge: 60, now: now.addingTimeInterval(30)))
        XCTAssertFalse(freshness.isFresh(maxAge: 60, now: now.addingTimeInterval(61)))
        LoadEpoch.bump()
        XCTAssertFalse(freshness.isFresh(maxAge: 60, now: now), "another account's load is never fresh")
        freshness.markLoaded(at: now)
        freshness.reset()
        XCTAssertFalse(freshness.isFresh(maxAge: 60, now: now))
    }

    // MARK: Account change

    func testTripsResetClearsDraftsAndLoadedState() {
        let store = TripsStore()
        let tripID = UUID()
        var block = ContentBlock(type: .text)
        BlockSmartEdit.setRuns([RichRun(text: "unsaved")], on: &block)
        store.notesDrafts.update(tripID, blocks: [block], base: [], token: "t")
        XCTAssertNotNil(store.notesDrafts.draft(for: tripID), "precondition: a draft exists")
        store.hasLoaded = true
        store.loadError = "old"

        store.resetForAccountChange()

        XCTAssertNil(store.notesDrafts.draft(for: tripID), "the old account's draft is gone")
        XCTAssertFalse(store.hasLoaded)
        XCTAssertNil(store.loadError)
        XCTAssertNil(store.lastLoadFailure)
        XCTAssertTrue(store.trips.isEmpty)
    }

    func testEveryStoreResetEmptiesIt() {
        let family = FamilyStore()
        family.resetForAccountChange()
        XCTAssertTrue(family.members.isEmpty)
        XCTAssertNil(family.currentMember)

        let dates = DateNightsStore()
        dates.resetForAccountChange()
        XCTAssertTrue(dates.dates.isEmpty)

        let events = EventsStore()
        events.resetForAccountChange()
        XCTAssertTrue(events.events.isEmpty)
    }

    // MARK: ActionErrors

    func testReportShowsTheActionAndReason() {
        let errors = ActionErrors.shared
        let original = errors.presenter
        defer { errors.presenter = original; errors.clear() }
        var shown: [String] = []
        errors.presenter = { shown.append($0) }

        struct Boom: LocalizedError { var errorDescription: String? { "Network is down." } }
        errors.report("save the trip", Boom())
        XCTAssertEqual(shown, ["Couldn't save the trip. Network is down."])
        XCTAssertEqual(errors.message, "Couldn't save the trip. Network is down.")
    }

    func testCancellationIsNotReported() async {
        let errors = ActionErrors.shared
        let original = errors.presenter
        defer { errors.presenter = original; errors.clear() }
        var shown: [String] = []
        errors.presenter = { shown.append($0) }

        errors.report("load", CancellationError())
        errors.report("load", URLError(.cancelled))
        let result: Int? = await errors.attempt("delete the note") { throw CancellationError() }
        XCTAssertNil(result)
        XCTAssertTrue(shown.isEmpty)
    }

    func testAttemptReturnsTheValueOrNilAndReports() async {
        let errors = ActionErrors.shared
        let original = errors.presenter
        defer { errors.presenter = original; errors.clear() }
        var shown: [String] = []
        errors.presenter = { shown.append($0) }

        let ok: Int? = await errors.attempt("count") { 3 }
        XCTAssertEqual(ok, 3)
        XCTAssertTrue(shown.isEmpty)
        let failed: Int? = await errors.attempt("count") { throw URLError(.notConnectedToInternet) }
        XCTAssertNil(failed)
        XCTAssertEqual(shown.count, 1)
        XCTAssertTrue(shown[0].hasPrefix("Couldn't count."))
    }

    // MARK: Session classification

    func testPermissionDeniedIsRecognised() {
        XCTAssertTrue(SessionRules.isPermissionDenied(PostgrestError(code: "42501", message: "permission denied for table fam_trips")))
        XCTAssertTrue(SessionRules.isPermissionDenied(PostgrestError(message: "Permission denied for table fam_events")))
        XCTAssertFalse(SessionRules.isPermissionDenied(PostgrestError(code: "PGRST116", message: "no rows")))
        XCTAssertFalse(SessionRules.isPermissionDenied(URLError(.timedOut)))
    }

    func testDeadSessionIsOnlyAnAuthRefusal() {
        let url = URL(string: "https://example.invalid/auth/v1/token")!
        func api(_ status: Int, _ code: String) -> AuthError {
            .api(message: "x", errorCode: ErrorCode(code), underlyingData: Data(),
                 underlyingResponse: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        XCTAssertTrue(SessionRules.isDeadSessionResponse(api(400, "refresh_token_not_found")))
        XCTAssertTrue(SessionRules.isDeadSessionResponse(api(403, "session_not_found")))
        XCTAssertFalse(SessionRules.isDeadSessionResponse(api(500, "refresh_token_not_found")), "a server error is not a dead session")
        XCTAssertFalse(SessionRules.isDeadSessionResponse(api(400, "validation_failed")))
        XCTAssertFalse(SessionRules.isDeadSessionResponse(URLError(.notConnectedToInternet)), "offline keeps the session")
    }

    // MARK: TripDetailStore post-write reload (horizon#2 review)

    private func todo(_ title: String, trip: UUID) -> TripTodo {
        TripTodo(id: UUID(), tripID: trip, familyID: UUID(), title: title, done: false,
                 dueDate: nil, sort: 0, createdBy: nil)
    }

    /// A reload after a write must not join a flight that started before the write:
    /// it fetches again, and the older flight (which finishes last) must not publish.
    func testPostWriteReloadDoesNotJoinAndNewerResultWins() async throws {
        let trip = UUID()
        let store = TripDetailStore(tripID: trip)
        let before = [todo("before the write", trip: trip)]
        let after = [todo("after the write", trip: trip)]
        let counter = Counter()
        store.fetchSnapshot = { _ in
            counter.value += 1
            if counter.value == 1 {
                try? await Task.sleep(for: .milliseconds(300))
                return TripDetailStore.LoadSnapshot(todos: before)
            }
            return TripDetailStore.LoadSnapshot(todos: after)
        }
        let first = Task { await store.load() }
        try await Task.sleep(for: .milliseconds(50))
        await store.load(joining: false)
        await first.value
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(counter.value, 2, "the post-write reload sent its own request")
        XCTAssertEqual(store.todos.map(\.title), ["after the write"], "the older flight did not publish over the newer one")
        XCTAssertFalse(store.isLoading)
    }

    /// A write that lands while a flight is on the wire must not cost the whole load:
    /// the flight fetches again and publishes the second answer.
    func testWriteDuringFlightRefetchesAndPublishes() async throws {
        let trip = UUID()
        let store = TripDetailStore(tripID: trip)
        let stale = [todo("read before the write", trip: trip)]
        let fresh = [todo("read after the write", trip: trip)]
        let counter = Counter()
        store.fetchSnapshot = { s in
            counter.value += 1
            if counter.value == 1 {
                s.noteWrite()   // her write lands while the first fetch is on the wire
                return TripDetailStore.LoadSnapshot(todos: stale)
            }
            return TripDetailStore.LoadSnapshot(todos: fresh)
        }
        await store.load()
        XCTAssertEqual(counter.value, 2, "the contended snapshot was refetched inside the same flight")
        XCTAssertEqual(store.todos.map(\.title), ["read after the write"], "the second fetch published")
        XCTAssertFalse(store.isLoading)
        XCTAssertEqual(store.pendingFollowUps, 0)
    }

    /// Writes on every try: nothing from the flight publishes, but a later load is
    /// scheduled and publishes, so a never-loaded list does not stay empty.
    func testStillContendedFlightSchedulesALaterLoadThatPublishes() async throws {
        let trip = UUID()
        let store = TripDetailStore(tripID: trip)
        let counter = Counter()
        store.fetchSnapshot = { s in
            counter.value += 1
            if counter.value <= TripDetailStore.maxFetchesPerFlight {
                s.noteWrite()
                return TripDetailStore.LoadSnapshot(todos: [self.todo("contended", trip: trip)])
            }
            return TripDetailStore.LoadSnapshot(todos: [self.todo("follow-up", trip: trip)])
        }
        await store.load()
        XCTAssertEqual(counter.value, TripDetailStore.maxFetchesPerFlight, "bounded retries")
        XCTAssertTrue(store.todos.isEmpty, "nothing read under contention published")
        XCTAssertFalse(store.isLoading)
        XCTAssertEqual(store.pendingFollowUps, 1, "a later load is scheduled")
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(counter.value, TripDetailStore.maxFetchesPerFlight + 1)
        XCTAssertEqual(store.todos.map(\.title), ["follow-up"], "the follow-up published")
        XCTAssertEqual(store.pendingFollowUps, 0)
    }

    func testOrdinaryLoadJoinsTheRunningFlight() async throws {
        let trip = UUID()
        let store = TripDetailStore(tripID: trip)
        let counter = Counter()
        store.fetchSnapshot = { _ in
            counter.value += 1
            try? await Task.sleep(for: .milliseconds(100))
            return TripDetailStore.LoadSnapshot(todos: [])
        }
        let a = Task { await store.load() }
        try await Task.sleep(for: .milliseconds(20))
        await store.load()
        await a.value
        XCTAssertEqual(counter.value, 1, "a plain load joined the flight in progress")
        XCTAssertFalse(store.isLoading)
    }

    // MARK: Bank links (fam_trip_txn_links)

    private func expense(_ trip: UUID, amount: Double = 50) -> Expense {
        Expense(tripID: trip, description: "Dinner", amount: amount)
    }

    func testBankMarksNotPublishedWhenExpensesDidNotLoad() async {
        let trip = UUID()
        let store = TripDetailStore(tripID: trip)
        store.accountKey = { "test" }
        store.fetchSnapshot = { _ in
            TripDetailStore.LoadSnapshot(expenses: nil, bankMarks: [TripTxnLink(tripID: trip, cents: 1500)])
        }
        await store.load()
        XCTAssertNil(store.bankMarks, "a link without its expenses would read as bank-only")
        XCTAssertEqual(store.tripTotal, 0)
    }

    func testPreviousBankMarksKeptWhenLinkFetchFails() async {
        let trip = UUID()
        let e = expense(trip)
        let mark = TripTxnLink(tripID: trip, expenseID: e.id, cents: 5240)
        let store = TripDetailStore(tripID: trip)
        store.accountKey = { "test" }
        let calls = Counter()
        store.fetchSnapshot = { _ in
            calls.value += 1
            return TripDetailStore.LoadSnapshot(expenses: ([e], []), bankMarks: calls.value == 1 ? [mark] : nil)
        }
        await store.load(joining: false)
        XCTAssertEqual(store.bankMarks, [mark])
        XCTAssertEqual(store.tripTotal, 52.40, accuracy: 0.0001)
        await store.load(joining: false)
        XCTAssertEqual(store.bankMarks, [mark], "a failed link fetch keeps the last links")
        XCTAssertEqual(store.tripTotal, 52.40, accuracy: 0.0001)
    }

    func testNilBankMarksFallBackToTypedAmounts() async {
        let trip = UUID()
        let store = TripDetailStore(tripID: trip)
        store.accountKey = { "test" }
        store.fetchSnapshot = { _ in TripDetailStore.LoadSnapshot(expenses: ([self.expense(trip)], []), bankMarks: nil) }
        await store.load(joining: false)
        XCTAssertNil(store.bankMarks)
        XCTAssertEqual(store.tripTotal, 50)
    }

    func testDeleteMirrorsServerSetNullOnLinks() {
        let trip = UUID()
        let e = expense(trip)
        let store = TripDetailStore(tripID: trip)
        store.expenses = [e]
        store.bankMarks = [TripTxnLink(tripID: trip, expenseID: e.id, cents: 5240)]
        XCTAssertEqual(store.tripTotal, 52.40, accuracy: 0.0001)
        store.expenses = []          // what deleteExpense does first
        store.mirrorExpenseDeleted(e.id)
        XCTAssertNil(store.bankMarks?.first?.expenseID)
        XCTAssertEqual(store.tripTotal, 52.40, accuracy: 0.0001)
    }

    func testDismissBankMatchIsDeviceLocalAndRestoresSeparateCounting() {
        let trip = UUID()
        let e = Expense(tripID: trip, description: "Blue Bottle coffee", amount: 12,
                        spentOn: dateOnly(from: "2026-12-10"))
        let l = TripTxnLink(tripID: trip, cents: 1200, txnDate: "2026-12-10", merchant: "Blue Bottle")
        let suite = "LoadReliabilityTests.\(UUID().uuidString)"
        let store = TripDetailStore(tripID: trip)
        store.accountKey = { suite }
        store.expenses = [e]; store.bankMarks = [l]; store.pairDismissals = []
        XCTAssertEqual(store.tripTotal, 12, accuracy: 0.0001)
        store.dismissBankMatch(linkID: l.id)
        XCTAssertEqual(store.tripTotal, 24, accuracy: 0.0001)
        UserDefaults.standard.removeObject(forKey: BankMatchDismissals.key(account: suite))
    }

    func testPairDismissalsPublishWithExpensesAndKeepLastOnFailure() async {
        let trip = UUID()
        let e = expense(trip)
        let d = TripPairDismissal(expenseID: e.id, txnID: UUID())
        let store = TripDetailStore(tripID: trip)
        store.accountKey = { "test" }
        let calls = Counter()
        store.fetchSnapshot = { _ in
            calls.value += 1
            switch calls.value {
            case 1: return TripDetailStore.LoadSnapshot(expenses: nil, bankMarks: [], pairDismissals: [d])
            case 2: return TripDetailStore.LoadSnapshot(expenses: ([e], []), bankMarks: [], pairDismissals: [d])
            default: return TripDetailStore.LoadSnapshot(expenses: ([e], []), bankMarks: [], pairDismissals: nil)
            }
        }
        await store.load(joining: false)
        XCTAssertNil(store.pairDismissals, "not published without expenses")
        await store.load(joining: false)
        XCTAssertEqual(store.pairDismissals, [d])
        await store.load(joining: false)
        XCTAssertEqual(store.pairDismissals, [d], "a failed read keeps the last")
    }

    func testRestoreBankMatchesUndoesCountSeparately() {
        let trip = UUID()
        let e = Expense(tripID: trip, description: "Blue Bottle coffee", amount: 12,
                        spentOn: dateOnly(from: "2026-12-10"))
        let l = TripTxnLink(tripID: trip, cents: 1200, txnDate: "2026-12-10", merchant: "Blue Bottle")
        let suite = "LoadReliabilityTests.\(UUID().uuidString)"
        let store = TripDetailStore(tripID: trip)
        store.accountKey = { suite }
        store.expenses = [e]; store.bankMarks = [l]; store.pairDismissals = []
        store.dismissBankMatch(linkID: l.id)
        XCTAssertEqual(store.separatelyCountedCount, 1)
        store.restoreBankMatches()
        XCTAssertEqual(store.tripTotal, 12, accuracy: 0.0001)
        XCTAssertEqual(store.separatelyCountedCount, 0)
        UserDefaults.standard.removeObject(forKey: BankMatchDismissals.key(account: suite))
    }
}
