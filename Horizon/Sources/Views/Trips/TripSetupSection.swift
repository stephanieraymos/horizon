import SwiftUI
import Observation
import AppShellKit

/// The pure parts of the trip setup section (horizon#22, phase 3e): what the ledger says about one
/// trip. Day keys ("yyyy-MM-dd") and ordinals only; no `Date` comparison anywhere.
enum TripSetupSummary {
    static let created = "created"

    struct Counts: Equatable {
        var vacation = 0
        var habit = 0
        var isEmpty: Bool { vacation == 0 && habit == 0 }
    }

    /// The last day she is away, for the trim offer: the window's end, or, when she ended Trip Mode
    /// before it began (`TripModeRule.window` is nil then), that end day itself, so days created for the
    /// trip are still offered for removal. Otherwise the trip's own end.
    static func effectiveEnd(candidate: TripModeCandidate, override: TripModeOverrideDays?) -> String? {
        if let window = TripModeRule.window(for: candidate, override: override) { return window.end }
        guard candidate.isTrip, !candidate.isArchived, candidate.isTraveller,
              let plannedStart = candidate.startDay, let s = TripModeDay.ordinal(plannedStart),
              let raw = override?.endsOn, let o = TripModeDay.ordinal(raw) else { return candidate.endDay }
        var plannedEnd = s
        if let rawEnd = candidate.endDay, let e = TripModeDay.ordinal(rawEnd), s < e { plannedEnd = e }
        var startOrd = s
        if let rawStart = override?.startsOn, let so = TripModeDay.ordinal(rawStart),
           so < s, s - so <= TripModeRule.maxEarlyStartDays { startOrd = so }
        // The same "ended before it began" test the rule uses to drop the window.
        return (o < plannedEnd && o == startOrd - 1) ? raw : candidate.endDay
    }

    /// Created days that fall after the kept range, and the range to keep.
    struct Trim: Equatable {
        let days: Int
        let keepFrom: String
        let keepTo: String
    }

    private static func isCreated(_ row: TripSetupLedgerRow, trip tripID: String) -> Bool {
        row.outcome == created && row.tripID.uppercased() == tripID.uppercased()
    }

    /// Ledger rows with outcome `created` for this trip, per target. A habit row is one habit on
    /// one day, so Orbit's count is "habit days".
    static func counts(rows: [TripSetupLedgerRow], tripID: String) -> Counts {
        var c = Counts()
        for row in rows where isCreated(row, trip: tripID) {
            switch row.setupTarget {
            case .spectVacation: c.vacation += 1
            case .orbitHabitSkip: c.habit += 1
            case nil: break
            }
        }
        return c
    }

    /// Valid day keys of this trip's created rows, sorted, one entry per distinct day.
    static func createdDays(rows: [TripSetupLedgerRow], tripID: String) -> [String] {
        var seen = Set<String>()
        for row in rows where isCreated(row, trip: tripID) {
            if let day = row.day, TripModeDay.ordinal(day) != nil { seen.insert(String(day.prefix(10))) }
        }
        return seen.sorted()   // yyyy-MM-dd sorts as text
    }

    /// The "N days are after your return" offer. `effectiveEnd` is the last day she is away: the
    /// return day, or the day she ended Trip Mode early. Nil when no created day is after it.
    /// The kept range starts at the first created day or the departure day, whichever is earlier.
    static func trim(rows: [TripSetupLedgerRow], tripID: String, departDay: String?, effectiveEnd: String?) -> Trim? {
        guard let effectiveEnd, let endOrdinal = TripModeDay.ordinal(effectiveEnd) else { return nil }
        let days = createdDays(rows: rows, tripID: tripID)
        let after = days.filter { (TripModeDay.ordinal($0) ?? Int.min) > endOrdinal }
        guard !after.isEmpty else { return nil }
        var from = days.first ?? effectiveEnd
        if let departDay, let d = TripModeDay.ordinal(departDay), let f = TripModeDay.ordinal(from), d < f { from = departDay }
        return Trim(days: after.count, keepFrom: from, keepTo: effectiveEnd)
    }

    static func resultMessage(undone: Int, changed: Int) -> String {
        changed > 0 ? "Removed \(undone). \(changed) you had changed \(changed == 1 ? "was" : "were") kept."
                    : "Removed \(undone)."
    }

    static func daysAfterReturn(_ n: Int) -> String {
        n == 1 ? "1 day is after your return." : "\(n) days are after your return."
    }

    static func title(for target: TripSetupTarget) -> String {
        switch target {
        case .spectVacation: return "Vacation days in Spect"
        case .orbitHabitSkip: return "Habit days skipped in Orbit"
        }
    }
}

/// The signed-in member's trip setup ledger (`fam_trip_setup_items`), read through AppShellKit's
/// `TripSetupClient`. Loads like the other stores: single-flight, publishes only on success and
/// only for the account that asked. A failed load changes nothing and leaves `hasLoaded` false, so
/// the section stays hidden: a failed read is never shown as "0 days".
@Observable
@MainActor
final class TripSetupStore {
    private(set) var rows: [TripSetupLedgerRow] = []
    private(set) var hasLoaded = false
    /// The last undo / trim answer per trip, shown as a line in the section.
    private(set) var notices: [String: String] = [:]
    private(set) var isWorking = false

    @ObservationIgnored private(set) var lastLoadFailure: Error?
    @ObservationIgnored private let flight = LoadFlight("load.tripsetup")
    @ObservationIgnored private lazy var client = TripSetupClient(client: supabase)
    /// Trips on screen right now (canonical uppercase ids): the ledger is read for just these, so a
    /// long history never crowds the read limit.
    @ObservationIgnored private var watched: Set<String> = []

    /// A trip's section appeared or the app became active: watch the trip and read the ledger again.
    /// Single-flight; a failed read keeps `hasLoaded` as it was (hidden, never "0").
    func load(tripID: String) async {
        watched.insert(tripID.uppercased())
        await load()
    }

    func stopWatching(tripID: String) {
        watched.remove(tripID.uppercased())
    }

    func load(joining: Bool = true) async {
        #if DEBUG
        guard !DemoMode.isActive else { return }
        #endif
        try? await flight.run(joining: joining) { [weak self] in
            await self?.performLoad()
        }
    }

    private func performLoad() async {
        let epoch = LoadEpoch.current
        guard supabase.auth.currentUser?.id != nil else { return }
        do {
            // A section may start watching while this read is out: read again until the set holds still.
            var ids = watched
            var fetched = try await client.ledger(tripIDs: ids.sorted())
            var passes = 1
            while ids != watched, passes < 3 {
                ids = watched
                fetched = try await client.ledger(tripIDs: ids.sorted())
                passes += 1
            }
            guard LoadFlight.isCurrent(epoch) else { return }
            rows = fetched
            lastLoadFailure = nil
            hasLoaded = true
        } catch {
            guard LoadFlight.isCurrent(epoch), !ActionErrors.isCancellation(error) else { return }
            lastLoadFailure = error
        }
    }

    func resetForAccountChange() {
        flight.cancel()
        watched = []
        rows = []
        notices = [:]
        hasLoaded = false
        isWorking = false
        lastLoadFailure = nil
    }

    func notice(for tripID: String) -> String? { notices[tripID.uppercased()] }

    // MARK: Actions (each reports its own failure; true = done)

    /// All of this app's created days for the trip, in one tap.
    @discardableResult
    func undo(tripID: String, target: TripSetupTarget) async -> Bool {
        await run("remove these days", tripID: tripID, target: target) { client in
            try await client.undo(tripID: tripID, target: target)
        }
    }

    /// Everything created for this app outside `keepFrom ... keepTo`.
    @discardableResult
    func trim(tripID: String, target: TripSetupTarget, keepFrom: String, keepTo: String) async -> Bool {
        await run("remove these days", tripID: tripID, target: target) { client in
            try await client.trim(tripID: tripID, target: target, keepFrom: keepFrom, keepTo: keepTo)
        }
    }

    private func run(_ action: String, tripID: String, target: TripSetupTarget,
                     _ call: (TripSetupClient) async throws -> TripSetupUndoResult) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        #if DEBUG
        if DemoMode.isActive {   // local only: no session, no write
            let key = tripID.uppercased()
            let before = rows.count
            rows.removeAll { $0.tripID.uppercased() == key && $0.setupTarget == target && $0.outcome == TripSetupSummary.created }
            notices[key] = TripSetupSummary.resultMessage(undone: before - rows.count, changed: 0)
            return true
        }
        #endif
        let epoch = LoadEpoch.current
        do {
            let result = try await call(client)
            // A refusal is a normal answer from the RPC, not an error: it must not look done.
            if result.refused {
                ActionErrors.shared.report("Couldn't \(action). You don't have permission to change this.")
                return false
            }
            flight.noteWrite()
            if LoadFlight.isCurrent(epoch) {
                notices[tripID.uppercased()] = TripSetupSummary.resultMessage(undone: result.undone, changed: result.changed)
            }
            await load(joining: false)
            return true
        } catch {
            ActionErrors.shared.report(action, error)
            return false
        }
    }

    #if DEBUG
    /// `-HorizonDemo`: a fake ledger so the section shows with no network call.
    func seedForDemo(_ demoRows: [TripSetupLedgerRow]) {
        rows = demoRows
        notices = [:]
        lastLoadFailure = nil
        hasLoaded = true
    }
    #endif
}

/// "Vacation days in Spect: 4 · Undo" and "Habit days skipped in Orbit: 12 · Undo" on a trip's detail,
/// under the Trip Mode card: what Trip Mode's setup added for this trip, and the way to take it back.
/// Shown only to a traveller on the trip and only when the ledger has something to show. Strings never
/// carry the trip's name or destination.
struct TripSetupSection: View {
    let trip: Trip

    @Environment(FamilyStore.self) private var family
    @Environment(TripModeStore.self) private var tripMode
    @Environment(TripSetupStore.self) private var setup
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var pending: Pending?

    private enum Pending: Identifiable {
        case undo(TripSetupTarget)
        case trim(TripSetupSummary.Trim)
        var id: String {
            switch self {
            case .undo(let t): return "undo-\(t.rawValue)"
            case .trim: return "trim"
            }
        }
    }

    private var tripKey: String { trip.id.uuidString }

    /// The traveller gate: nothing is read for a trip she is not on, nor before Trip Mode can answer.
    private var isTraveller: Bool {
        guard trip.kind == .trip, !trip.archived, tripMode.hasLoaded, family.hasLoaded,
              let me = family.currentMember else { return false }
        return tripMode.candidate(trip, me: me).isTraveller
    }

    private var counts: TripSetupSummary.Counts { TripSetupSummary.counts(rows: setup.rows, tripID: tripKey) }
    private var notice: String? { setup.notice(for: tripKey) }

    /// The last away day: the return day, or the day she ended Trip Mode early.
    private var trimOffer: TripSetupSummary.Trim? {
        guard let me = family.currentMember else { return nil }
        let candidate = tripMode.candidate(trip, me: me)
        let end = TripSetupSummary.effectiveEnd(candidate: candidate, override: tripMode.override(for: trip.id)?.days)
        return TripSetupSummary.trim(rows: setup.rows, tripID: tripKey, departDay: candidate.startDay, effectiveEnd: end)
    }

    var body: some View {
        if isTraveller {
            content
                // Every time it appears, and when the app comes back: the ledger changes in Spect and Orbit.
                .task(id: trip.id) { await setup.load(tripID: tripKey) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await setup.load(tripID: tripKey) } }
                }
                .onDisappear { setup.stopWatching(tripID: tripKey) }
        }
    }

    @ViewBuilder private var content: some View {
        // A failed or unfinished load shows nothing, never "0".
        if setup.hasLoaded, !counts.isEmpty || notice != nil {
            VStack(alignment: .leading, spacing: 10) {
                Label("Trip setup", systemImage: "checklist")
                    .font(.headline).foregroundStyle(Theme.Colors.brand)
                if counts.vacation > 0 { line(.spectVacation, count: counts.vacation) }
                if counts.habit > 0 { line(.orbitHabitSkip, count: counts.habit) }
                if let trim = trimOffer { trimLine(trim) }
                if let notice {
                    Text(notice).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(notice)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .contain)
            .confirmationDialog(dialogTitle, isPresented: isPending, titleVisibility: .visible, presenting: pending) { item in
                Button(confirmTitle(item), role: .destructive) { confirm(item) }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(dialogMessage(item))
            }
        }
    }

    // MARK: Rows

    private func line(_ target: TripSetupTarget, count: Int) -> some View {
        row(text: "\(TripSetupSummary.title(for: target)): \(count)", button: "Undo",
            label: "Undo \(TripSetupSummary.title(for: target))",
            hint: "Removes all \(count). Days you changed are kept.") { pending = .undo(target) }
    }

    private func trimLine(_ trim: TripSetupSummary.Trim) -> some View {
        row(text: TripSetupSummary.daysAfterReturn(trim.days), button: "Remove them?",
            label: "Remove the \(trim.days) \(trim.days == 1 ? "day" : "days") after your return",
            hint: "Days you changed are kept.") { pending = .trim(trim) }
    }

    /// Text and button side by side, stacked at accessibility sizes so neither is clipped.
    private func row(text: String, button: String, label: String, hint: String,
                     _ action: @escaping () -> Void) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
        return layout {
            Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            if !dynamicTypeSize.isAccessibilitySize { Text("·").foregroundStyle(.secondary).accessibilityHidden(true) }
            Button(button, action: action)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
                .disabled(setup.isWorking)
                .accessibilityLabel(label)
                .accessibilityHint(hint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Confirmation

    private var isPending: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    private var dialogTitle: String {
        switch pending {
        case .undo(let t): return "Remove all \(TripSetupSummary.title(for: t).lowercasedFirst)?"
        case .trim(let t): return "Remove \(t.days) \(t.days == 1 ? "day" : "days") after your return?"
        case nil: return ""
        }
    }

    private func dialogMessage(_ item: Pending) -> String {
        "Days you have edited since are kept."
    }

    private func confirmTitle(_ item: Pending) -> String {
        switch item {
        case .undo: return "Remove days"
        case .trim: return "Remove"
        }
    }

    private func confirm(_ item: Pending) {
        let id = trip.id.uuidString
        let trim = trimOffer
        Task {
            switch item {
            case .undo(let target):
                await setup.undo(tripID: id, target: target)
            case .trim:
                // Trim both apps to the same kept range; a target with nothing to remove answers 0.
                guard let trim else { return }
                for target in TripSetupTarget.allCases {
                    guard await setup.trim(tripID: id, target: target, keepFrom: trim.keepFrom, keepTo: trim.keepTo) else { return }
                }
            }
        }
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
