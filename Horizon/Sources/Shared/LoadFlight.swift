import Foundation
import Supabase

/// Bumped at every boundary a shared load must never be carried across: sign-out
/// and account change. A `LoadFlight` started before the bump is not joined after
/// it, and a load that finishes after it does not publish (see `LoadFlight.run`).
/// Copied from Orbit (`orbit-ios/Orbit/Sources/Utilities/LoadFlight.swift`).
@MainActor
enum LoadEpoch {
    private(set) static var current = 0
    static func bump() { current += 1 }
}

/// One load in flight for a store, shared by every caller that arrives while it
/// runs under the same conditions. Before this, RootView's launch loads and the
/// Home / Countdowns / Plans `.task`s each sent their own copy of the same
/// requests (`fam_trips` and its four lists, `fam_events`, `fam_family_members`).
///
/// A flight is joined only when it was started under the same `Stamp`: the same
/// `LoadEpoch` (no sign-out since), the same uid and access token, the same local
/// day, and no local write to the store since (`noteWrite()`), and only within
/// `joinWindow` of its start. Otherwise the caller starts its own flight; the
/// older one finishes but can no longer be joined.
///
/// The work runs in an unstructured Task, so a caller whose `.task` is cancelled
/// (a tab switch, a sidebar remount) does not cancel the request the other
/// callers are waiting on.
@MainActor
final class LoadFlight {
    struct Stamp: Equatable {
        let epoch: Int
        let session: SessionKey
        let day: String
        let generation: Int
    }

    /// Who a request went out as: the uid AND the access token (hashed), so a
    /// caller that refreshed its token never joins a flight sent on the old one.
    struct SessionKey: Equatable {
        let uid: UUID?
        let token: Int?

        @MainActor static var current: SessionKey {
            let session = supabase.auth.currentSession
            return SessionKey(uid: session?.user.id ?? supabase.auth.currentUser?.id,
                              token: session?.accessToken.hashValue)
        }
    }

    private struct Flight {
        let id: UUID
        let task: Task<Void, Error>
        let stamp: Stamp
        let startedAt: Date
    }

    /// A flight older than this is not joined: a request still pending after ten
    /// seconds is more likely stuck than about to answer.
    static let joinWindow: TimeInterval = 10

    private let label: String
    private var flight: Flight?
    /// Bumped by `noteWrite()`. A flight started before a local write may have
    /// read the table before it, so a load asked for after the write must not
    /// settle for it.
    private var generation = 0

    /// Tests only: replaces the live session lookup, which needs a signed-in client.
    var sessionKey: @MainActor () -> SessionKey = { .current }

    init(_ label: String) { self.label = label }

    /// The store changed its own rows: never join a flight begun before this.
    func noteWrite() { generation += 1 }

    /// Account change: forget the flight (and make sure nothing joins it).
    func cancel() {
        flight?.task.cancel()
        flight = nil
        generation += 1
    }

    /// Whether a request is on the wire right now.
    var isRunning: Bool { flight != nil }

    /// The `LoadEpoch` the CURRENT caller started under. A store compares it with
    /// `LoadEpoch.current` after its awaits, before publishing: a load that began
    /// before a sign-out must not put the old account's rows back on screen.
    static func isCurrent(_ epoch: Int) -> Bool { epoch == LoadEpoch.current }

    /// Runs `work`, or joins the flight already running under the same stamp.
    /// `joining: false` always sends — for a caller reacting to a change that may
    /// have landed after the running flight read the table (pull-to-refresh).
    func run(joining: Bool = true,
             _ work: @escaping @MainActor @Sendable () async throws -> Void) async throws {
        let stamp = Stamp(epoch: LoadEpoch.current,
                          session: sessionKey(),
                          day: Self.localDay(Date()),
                          generation: generation)
        if joining, let f = flight, f.stamp == stamp,
           Date().timeIntervalSince(f.startedAt) < Self.joinWindow {
            #if DEBUG
            PerfProbe.hit("join." + label)
            #endif
            return try await f.task.value
        }
        #if DEBUG
        PerfProbe.hit(label)
        #endif
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            // Cleared by the flight itself as it finishes, so nobody joins a
            // flight that has already ended — and a newer flight is never cleared.
            defer { if self?.flight?.id == id { self?.flight = nil } }
            try await work()
        }
        flight = Flight(id: id, task: task, stamp: stamp, startedAt: Date())
        try await task.value
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func localDay(_ date: Date) -> String { dayFormatter.string(from: date) }
}

/// "Load if the last successful load is older than `maxAge`", for the launch and
/// tab-appear paths. Stamped only after a load SUCCEEDS (`markLoaded`), so a
/// failed load is retried by the next caller, never remembered as done.
@MainActor
struct LoadFreshness {
    private(set) var loadedAt: Date?
    private var epoch = -1

    func isFresh(maxAge: TimeInterval, now: Date = Date()) -> Bool {
        guard let loadedAt, epoch == LoadEpoch.current else { return false }
        return now.timeIntervalSince(loadedAt) < maxAge
    }

    /// A load has succeeded under the current account (however long ago).
    var hasLoaded: Bool { loadedAt != nil && epoch == LoadEpoch.current }

    mutating func markLoaded(at date: Date = Date()) {
        loadedAt = date
        epoch = LoadEpoch.current
    }

    mutating func reset() { loadedAt = nil; epoch = -1 }
}
