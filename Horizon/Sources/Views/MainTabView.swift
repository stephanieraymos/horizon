import SwiftUI
import AppShellKit
import SupabaseSessionKit

/// Horizon's tabs. First `maxPrimary` show in the bar, the rest in "More"; order
/// is user-customizable and synced (AppShellKit + app_tab_prefs). AppShell owns
/// each tab's NavigationStack, so every root view below is bare (no NavigationStack
/// of its own) — that's what avoids the nested-stack "pushes behind" bug.
enum HorizonTab: String, CaseIterable, ShellTab {
    // Events is the unified trips + countdowns board (replaces separate tabs).
    case home, countdowns, events, dates, someday, people

    var id: String { rawValue }

    /// Events owns its own navigation container: on regular×regular (iPad,
    /// Split View, the Duo's inner display) it's a NavigationSplitView — trip
    /// list beside trip detail — instead of AppShell's default single-column
    /// NavigationStack push. See `EventsBoardView`.
    var ownsNavigation: Bool { self == .events }

    var title: String {
        switch self {
        case .home:       "Home"
        case .countdowns: "Countdowns"
        // Trips, parties, dinners — the things you plan. "Events" beside a
        // Countdowns tab would read as the same idea twice.
        case .events:     "Plans"
        case .dates:   "Dates"
        case .someday: "Someday"
        case .people:  "People"
        }
    }

    var systemImage: String {
        switch self {
        case .home:       "house"
        case .countdowns: "hourglass"
        case .events:     "calendar"
        case .dates:   "heart"
        case .someday: "map"
        case .people:  "person.2"
        }
    }
}

/// A saved tab order predates Countdowns, and AppShell appends a tab a saved
/// order doesn't know about at the END — past the 4-tab bar, into More, which for
/// her is the same as not having it. So an order that has never seen
/// "countdowns" gets it right after Home. Read-side only: once she saves an order
/// that includes it (anywhere, More included) this leaves it exactly there.
enum HorizonTabOrder {
    nonisolated static func normalize(_ ids: [String]) -> [String] {
        let known = Set(HorizonTab.allCases.map(\.rawValue))
        var out: [String] = []
        for id in ids where known.contains(id) && !out.contains(id) { out.append(id) }
        guard !out.isEmpty else { return out }
        let countdowns = HorizonTab.countdowns.rawValue
        if !out.contains(countdowns) {
            let afterHome = out.firstIndex(of: HorizonTab.home.rawValue).map { $0 + 1 } ?? 0
            out.insert(countdowns, at: min(afterHome, out.count))
        }
        return out
    }
}

struct MainTabView: View {
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.verticalSizeClass) private var vSizeClass
    @State private var prefs = ShellPrefsStore(client: supabase, appKey: "horizon",
                                               normalizeOrder: HorizonTabOrder.normalize)
    /// The selected tab, owned here so it survives a shell swap (fold/unfold, Split
    /// View resize): both shells read and write it.
    @State private var selectedTab: String = HorizonTab.home.rawValue
    /// Settings is a sidebar-only row; it sits beside, not inside, `selectedTab`
    /// so the tab bar never receives an id it does not know.
    @State private var showsSettings = false
    /// What is open inside a tab, kept above this view so a shell swap (fold/unfold)
    /// does not drop it along with the tab's own view tree (horizon#9), and owned by
    /// RootView so an account change can clear it.
    @Bindable var continuity: ShellContinuity

    /// iPad and Mac get the sidebar shell when regular in BOTH directions; everything
    /// else is the AppShellKit tab bar. The unfolded iPhone Duo is regular x regular too
    /// but is a PHONE: the system draws its tabs as icons in the trailing strip, so a
    /// sidebar there only took 260 pt from the page. Same shell folded and unfolded, so a
    /// fold never swaps shells; the wide layouts (Home's two columns, Plans' list beside
    /// the plan) come from size classes, not from the shell.
    private var usesSidebar: Bool {
        hSizeClass == .regular && vSizeClass == .regular
            && UIDevice.current.userInterfaceIdiom != .phone
    }

    private var tabSelection: Binding<String> {
        Binding(get: { selectedTab },
                set: {
                    guard HorizonTab(rawValue: $0) != nil else { return }
                    selectedTab = $0
                    showsSettings = false
                })
    }

    var body: some View {
        Group {
            if usesSidebar {
                HorizonSidebarShell(selectedTab: tabSelection, showsSettings: $showsSettings)
            } else {
                AppShell(tabs: HorizonTab.allCases, maxPrimary: 4, prefs: prefs,
                         selection: tabSelection) { tab in
                    HorizonTabRoot(tab: tab)
                }
            }
        }
        // Settings is a sidebar-only row; unfolding back to the tab bar must not
        // leave it selected for the next time the sidebar shell appears.
        .onChange(of: usesSidebar) { _, now in
            if !now { showsSettings = false }
        }
        // Outside the `if` above on purpose: a sheet presented HERE is not part
        // of either shell, so a fold swaps the shell underneath it and the
        // editor (with its unsaved `@State` draft) stays on screen (horizon#9).
        // The generation is captured at render: a dismissal that arrives after an
        // account change belongs to the old account and is ignored.
        .sheet(item: $continuity.editor,
               onDismiss: { [generation = continuity.generation] in
                   continuity.editorDidDismiss(generation: generation)
               }) {
            ShellEditorView(editor: $0)
        }
        // Recovers a dismissal whose onDismiss never came (this view unmounted
        // mid-close); otherwise every editor would be refused from then on.
        .onAppear { continuity.shellDidAppear() }
        .environment(continuity)
    }
}

/// In-memory selection that must outlive a shell swap. Folding or unfolding the
/// iPhone Duo (or resizing a Split View window across regular width) replaces the
/// whole shell, so `@State` inside a tab is rebuilt from scratch: the open plan,
/// the Notes sheet and the selected note all used to close. Only the SELECTION is
/// kept, never unsaved edits (trip-note drafts have their own home,
/// `TripsStore.notesDrafts`). Deliberately not `@SceneStorage`: a cold launch
/// should start on the list, not push a plan.
@MainActor @Observable
final class ShellContinuity {
    /// The plan open in Plans: the pushed plan (compact) or the detail column's
    /// selection (regular).
    var openTrip: Trip?
    /// Home's Notes sheet is up.
    var showsNotes = false
    /// The note open in Notes: the editor sheet (compact) or the detail column.
    var openNote: TravelNote?
    /// A plan or countdown editor opened from inside a tab. `MainTabView`
    /// presents it above the shell, so folding mid-edit keeps the editor and
    /// everything typed into it; an in-tab sheet was torn down with the shell.
    var editor: ShellEditor? {
        didSet { if editor == nil, shown != nil, closingSince == nil { closingSince = now() } }
    }
    /// Bumped when the root editor sheet has finished closing, so a pushed screen
    /// can pop after its item was deleted from the editor (a pop issued while the
    /// sheet is still animating away can be dropped).
    private(set) var editorDismissals = 0
    /// The plan or countdown pushed from a tab root (Home, Countdowns), so a fold
    /// pushes it again on the new shell and an editor opened from it has its
    /// screen back underneath when it closes.
    var pushes: [HorizonTab: ShellPush] = [:]
    /// One level deeper: the plan or countdown pushed from a screen that is
    /// itself in `pushes` (Home's "See all" countdowns), so a fold rebuilds both.
    var nestedPushes: [HorizonTab: ShellPush] = [:]
    /// Unsaved edits in the Notes editor. The editor is a sheet at compact width
    /// and a split detail at regular width, so a fold rebuilds it either way;
    /// it restores from here and clears it on Save or Cancel.
    var noteDraft: NoteDraft?
    /// The trip-page tab each plan was last on (redesign T1), so a fold, a sidebar remount or a
    /// tab switch lands back on it. Only the selection; cleared on an account change.
    private(set) var tripTabs: [UUID: TripPageTab] = [:]

    func tripTab(for tripID: UUID) -> TripPageTab {
        TripPageTab.initial(remembered: tripTabs[tripID])
    }

    func setTripTab(_ tab: TripPageTab, for tripID: UUID) {
        if tripTabs[tripID] != tab { tripTabs[tripID] = tab }
    }

    /// The editor the root sheet is showing or still animating away. Set on
    /// present, cleared only when the sheet reports it has gone (`editorDidDismiss`):
    /// a sheet presented during the previous one's dismissal can be dropped.
    private var shown: ShellEditor?
    /// Requests that arrived while the root sheet was busy (`enqueue`), shown in
    /// order as each sheet finishes closing.
    private(set) var pending: [ShellEditor] = []
    /// The plan the editor that last closed belonged to (`ShellEditor.tripID`), so
    /// only that plan's screen reloads on `editorDismissals`.
    private(set) var lastDismissedTripID: UUID?
    /// Bumped by `resetForAccountChange`. The root sheet's `onDismiss` passes the
    /// value it was rendered with, so a late dismissal from the previous account's
    /// sheet cannot clear (or open a queued request over) the new account's editor.
    private(set) var generation = 0
    /// When `editor` went nil while `shown` was still set: the sheet started closing.
    /// A sheet's close animation takes well under a second; past `staleAfter` the
    /// `onDismiss` is presumed lost (its shell unmounted) and `present` recovers.
    private var closingSince: Date?
    static let staleAfter: TimeInterval = 2
    /// Injectable for tests.
    var now: () -> Date = Date.init

    /// Opens `kind` unless an editor is up or still closing: a second request must
    /// not replace (and so discard) the draft on screen. Returns whether it opened.
    @discardableResult
    func present(_ kind: ShellEditor.Kind, tripID: UUID? = nil) -> Bool {
        present(ShellEditor(kind: kind, tripID: tripID))
    }

    @discardableResult
    func present(_ request: ShellEditor) -> Bool {
        if isStaleClosing { finishDismissal(openingPending: false) }
        guard editor == nil, shown == nil else { return false }
        shown = request
        closingSince = nil
        editor = request
        return true
    }

    /// Opens `request` now if the root sheet is free, else once every sheet ahead
    /// of it has closed. Never drops it: a caller that has already cleared its own
    /// item must use this, not `present`.
    func enqueue(_ request: ShellEditor) {
        if !present(request) { pending.append(request) }
    }

    /// The root sheet has finished closing. Ignored unless it matches what this
    /// model thinks is closing: a dismissal from before an account change
    /// (`generation`), with nothing closing (already recovered), or while the
    /// editor it would close is still on screen.
    func editorDidDismiss(generation: Int? = nil) {
        if let generation, generation != self.generation { return }
        guard shown != nil, editor == nil else { return }
        finishDismissal(openingPending: true)
    }

    /// A shell appeared (a remount, or a fold swapping shells). A `shown` with no
    /// `editor`, closing for longer than any sheet animation, was left by a shell
    /// that unmounted before its `onDismiss` came: finish it and open what queued.
    /// Gated on the age so a fold mid-dismissal does not open the next sheet while
    /// the last one is still animating away.
    func shellDidAppear() {
        if isStaleClosing { finishDismissal(openingPending: true) }
    }

    private var isStaleClosing: Bool {
        guard editor == nil, shown != nil, let since = closingSince else { return false }
        return now().timeIntervalSince(since) > Self.staleAfter
    }

    private func finishDismissal(openingPending: Bool) {
        let closed = shown
        shown = nil
        closingSince = nil
        lastDismissedTripID = closed?.tripID
        editorDismissals += 1
        closed?.onDismiss?()
        if openingPending, editor == nil, !pending.isEmpty {
            present(pending.removeFirst())
        }
    }

    /// Sign-out or a different account (RootView): nothing the old account had
    /// open, pushed or typed may survive into the next one.
    func resetForAccountChange() {
        generation += 1   // the old sheet's late onDismiss is now ignored
        shown = nil   // the shell is torn down on sign-out; its onDismiss may never come
        closingSince = nil
        editor = nil
        pending = []
        openTrip = nil
        showsNotes = false
        openNote = nil
        noteDraft = nil
        pushes = [:]
        nestedPushes = [:]
        tripTabs = [:]
        lastDismissedTripID = nil
    }

    /// `tab`'s pushed plan, for `.navigationDestination(item:)`. Clearing it
    /// leaves a pushed countdown alone (and the reverse).
    func pushedTrip(in tab: HorizonTab) -> Binding<Trip?> {
        Binding(get: { if case .trip(let t)? = self.pushes[tab] { t } else { nil } },
                set: { new in
                    if let new { self.pushes[tab] = .trip(new) }
                    else if case .trip? = self.pushes[tab] { self.pushes[tab] = nil }
                })
    }

    func pushedCountdown(in tab: HorizonTab) -> Binding<CountdownRoute?> {
        Binding(get: { if case .countdown(let r)? = self.pushes[tab] { r } else { nil } },
                set: { new in
                    if let new { self.pushes[tab] = .countdown(new) }
                    else if case .countdown? = self.pushes[tab] { self.pushes[tab] = nil }
                })
    }

    /// The plan pushed from the screen in `pushes[tab]` (`nestedPushes`).
    func nestedTrip(in tab: HorizonTab) -> Binding<Trip?> {
        Binding(get: { if case .trip(let t)? = self.nestedPushes[tab] { t } else { nil } },
                set: { new in
                    if let new { self.nestedPushes[tab] = .trip(new) }
                    else if case .trip? = self.nestedPushes[tab] { self.nestedPushes[tab] = nil }
                })
    }

    func nestedCountdown(in tab: HorizonTab) -> Binding<CountdownRoute?> {
        Binding(get: { if case .countdown(let r)? = self.nestedPushes[tab] { r } else { nil } },
                set: { new in
                    if let new { self.nestedPushes[tab] = .countdown(new) }
                    else if case .countdown? = self.nestedPushes[tab] { self.nestedPushes[tab] = nil }
                })
    }

    /// Home's "See all" countdowns list is pushed. Popping it pops what it pushed.
    func showsAllCountdowns(in tab: HorizonTab) -> Binding<Bool> {
        Binding(get: { self.pushes[tab] == .allCountdowns },
                set: { shown in
                    if shown { self.pushes[tab] = .allCountdowns; self.nestedPushes[tab] = nil }
                    else if self.pushes[tab] == .allCountdowns { self.clearPushes(in: tab) }
                })
    }

    /// A tap on a tab in the sidebar opens it at its root.
    func clearPushes(in tab: HorizonTab) {
        pushes[tab] = nil
        nestedPushes[tab] = nil
    }

    /// Opens `note` in the Notes editor (nil closes it). A different note, or
    /// closing, drops the previous note's unsaved draft, as the editor always has.
    func setOpenNote(_ note: TravelNote?) {
        if note?.id != openNote?.id { noteDraft = nil }
        openNote = note
    }

    /// The saved draft for `noteID`, if the open draft is that note's.
    func noteDraft(for noteID: UUID) -> NoteDraft? {
        noteDraft?.note.id == noteID ? noteDraft : nil
    }
}

/// A Notes editor's unsaved state (see `ShellContinuity.noteDraft`).
struct NoteDraft {
    var note: TravelNote
    var blocks: [ContentBlock]
    var tagsText: String
}

/// What a tab root has pushed (see `ShellContinuity.pushes`).
enum ShellPush: Hashable {
    case trip(Trip)
    case countdown(CountdownRoute)
    /// Home's "See all" countdowns list.
    case allCountdowns
}

/// One editor request for `ShellContinuity.editor`. Its id is minted once per
/// request, so re-rendering `MainTabView` (as a fold does) keeps the same sheet.
struct ShellEditor: Identifiable {
    /// Which plan's screen asked for it, if any (`lastDismissedTripID`).
    var tripID: UUID? = nil
    /// Runs once the sheet has finished closing, before any queued request opens.
    var onDismiss: (() -> Void)? = nil
    enum Kind {
        /// A new plan, built once the family id is known (the sheet shows a
        /// loading line until then, as the in-tab sheets did).
        case newTrip((UUID) -> Trip)
        case editTrip(Trip)
        case event(existing: FamilyEvent?, prefillTitle: String? = nil, prefillDate: Date? = nil)
        /// Any other sheet a tab would have shown locally (`foldSafeSheet`).
        case view(() -> AnyView)
    }
    let id = UUID()
    let kind: Kind

    init(kind: Kind, tripID: UUID? = nil, onDismiss: (() -> Void)? = nil) {
        self.kind = kind
        self.tripID = tripID
        self.onDismiss = onDismiss
    }
}

/// The sheet content for a `ShellEditor`.
struct ShellEditorView: View {
    let editor: ShellEditor
    @Environment(FamilyStore.self) private var family

    var body: some View {
        Group {
            switch editor.kind {
            case .newTrip(let make):
                if let familyID = family.familyID {
                    TripEditView(trip: make(familyID))
                } else {
                    Text("Loading your family…").padding()
                }
            case .editTrip(let trip):
                TripEditView(trip: trip)
            case .event(let existing, let title, let date):
                EventEditView(existing: existing, prefillTitle: title, prefillDate: date)
            case .view(let make):
                make()
            }
        }
        // Already in a sheet: anything this opens must stay a local sheet.
        .environment(\.opensSheetsAboveShell, false)
    }
}

extension View {
    /// Hands an editor request to `MainTabView` instead of a sheet in this tab:
    /// when `item` is set it is cleared and `make(item)` is presented above the
    /// shell. Only for views that are never themselves inside a sheet; a root
    /// sheet cannot present while another sheet is up.
    func editorAboveShell<Item>(_ item: Binding<Item?>,
                                _ make: @escaping (Item) -> ShellEditor.Kind) -> some View {
        modifier(EditorAboveShell(item: item, make: make))
    }

    func editorAboveShell(_ isPresented: Binding<Bool>,
                          _ make: @escaping () -> ShellEditor.Kind) -> some View {
        editorAboveShell(Binding<Bool?>(
            get: { isPresented.wrappedValue ? true : nil },
            set: { isPresented.wrappedValue = $0 ?? false }), { _ in make() })
    }
}

private struct EditorAboveShell<Item>: ViewModifier {
    @Binding var item: Item?
    let make: (Item) -> ShellEditor.Kind
    @Environment(ShellContinuity.self) private var continuity

    func body(content: Content) -> some View {
        content.onChange(of: item != nil) { _, isSet in
            guard isSet, let value = item else { return }
            item = nil
            continuity.enqueue(ShellEditor(kind: make(value)))
        }
    }
}

extension EnvironmentValues {
    /// True inside `HorizonSidebarShell` (iPad, Mac), which has its own Notes and Settings rows.
    @Entry var inSidebarShell = false
    /// True where a `foldSafeSheet(aboveShell: nil)` may hand its sheet to
    /// `MainTabView`: set by a screen that is never inside a sheet (a plan pushed
    /// from a tab root), and reset to false inside every sheet, since a root
    /// sheet cannot present over another sheet.
    @Entry var opensSheetsAboveShell = false
    /// The plan whose screen a `foldSafeSheet` belongs to (set by `TripDetailView`),
    /// so closing it reloads only that plan.
    @Entry var sheetOwnerTripID: UUID? = nil
}

extension View {
    /// A `.sheet(item:)` that survives a fold (horizon#9). Where `aboveShell` is
    /// true (nil: read `opensSheetsAboveShell`) and the view is inside
    /// `MainTabView`, the item is cleared and the sheet is shown by the root
    /// editor sheet above both shells, so its `@State` draft outlives the shell
    /// swap. Elsewhere it is an ordinary local sheet. Only where the view is never
    /// itself inside a sheet.
    /// `onDismiss` runs once the sheet has finished closing, wherever it was shown.
    func foldSafeSheet<Item: Identifiable, Sheet: View>(
        item: Binding<Item?>, aboveShell: Bool? = nil, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Sheet) -> some View {
        modifier(FoldSafeSheet(item: item, aboveShell: aboveShell, onDismiss: onDismiss, sheet: content))
    }

    func foldSafeSheet<Sheet: View>(
        isPresented: Binding<Bool>, aboveShell: Bool? = nil, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Sheet) -> some View {
        foldSafeSheet(item: Binding<SheetFlag?>(
            get: { isPresented.wrappedValue ? SheetFlag() : nil },
            set: { isPresented.wrappedValue = $0 != nil }),
                      aboveShell: aboveShell, onDismiss: onDismiss, content: { _ in content() })
    }
}

/// The single item an `isPresented` fold-safe sheet stands for.
struct SheetFlag: Identifiable {
    var id: Int { 0 }
}

private struct FoldSafeSheet<Item: Identifiable, Sheet: View>: ViewModifier {
    @Binding var item: Item?
    let aboveShell: Bool?
    let onDismiss: (() -> Void)?
    let sheet: (Item) -> Sheet
    @Environment(ShellContinuity.self) private var continuity: ShellContinuity?
    @Environment(\.opensSheetsAboveShell) private var inherited
    @Environment(\.sheetOwnerTripID) private var ownerTripID

    private var root: ShellContinuity? { (aboveShell ?? inherited) ? continuity : nil }

    func body(content: Content) -> some View {
        let routed = root != nil
        content
            .sheet(item: Binding(get: { routed ? nil : item }, set: { item = $0 }), onDismiss: onDismiss) {
                sheet($0).environment(\.opensSheetsAboveShell, false)
            }
            .onChange(of: item?.id) { _, id in
                guard id != nil, let root, let value = item else { return }
                item = nil
                let make = sheet
                // Queued, never refused: `item` is already cleared, so a refusal
                // here would drop the request without a trace.
                root.enqueue(ShellEditor(kind: .view { AnyView(make(value)) },
                                         tripID: ownerTripID, onDismiss: onDismiss))
            }
    }
}

/// One tab's root view, shared by the tab bar and the sidebar shell.
struct HorizonTabRoot: View {
    let tab: HorizonTab

    var body: some View {
        switch tab {
        case .home:       HomeView()
        case .countdowns: CountdownsView(pushKey: .countdowns)
        case .events:     EventsBoardView()
        case .dates:      DatesView()
        case .someday:    SomedayView()
        case .people:     PeopleView()
        }
    }
}

struct PlaceholderTab: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(message)
            }
            .navigationTitle(title)
        }
    }
}

/// Settings — presented as a sheet from Home (no longer a tab).
struct SettingsView: View {
    /// True when shown as the sidebar shell's detail rather than a sheet: there is
    /// nothing to dismiss, so no Done button.
    var embedded = false
    @Environment(AuthSession.self) private var auth
    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss
    @State private var showTemplates = false
    @State private var showTravelers = false
    /// Non-nil while "Sign out?" is asking.
    @State private var confirmingSignOut: Bool?
    @State private var releaseStore = ReleaseNotesStore(client: supabase, appKey: "horizon")
    @AppStorage("notifications.enabled") private var notificationsEnabled = true
    /// horizon#5: default OFF until the on-device eval passes its gate.
    @AppStorage(CaptureRouter.onDeviceDefaultsKey) private var captureOnDevice = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Reminders", isOn: $notificationsEnabled)
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("Reminders to start packing, the night before a reservation, a heads-up before a date, and the morning of each countdown — plus a week’s notice for birthdays and anniversaries.")
                }
                Section("People") {
                    NavigationLink {
                        PeopleView()
                    } label: {
                        Label("Manage People", systemImage: "person.2.fill")
                    }
                    Button {
                        showTravelers = true
                    } label: {
                        Label("Travelers & Documents", systemImage: "person.text.rectangle")
                    }
                }
                Section("Trip planning") {
                    Button {
                        showTemplates = true
                    } label: {
                        Label("Packing Templates", systemImage: "suitcase.fill")
                    }
                }
                if OnDeviceCaptureParser.isAvailable {
                    Section {
                        Toggle("Read Quick Add on this device", isOn: $captureOnDevice)
                    } footer: {
                        Text("Uses Apple Intelligence to sort your note without sending it to a server. If it can’t, the note goes to the server as before. Experimental.")
                    }
                }
                Section("Account") {
                    LabeledContent("Signed in as", value: auth.userEmail ?? "—")
                    if let member = family.currentMember {
                        LabeledContent("Member", value: member.name)
                    }
                    Button("Sign Out", role: .destructive) { confirmingSignOut = true }
                }
                Section {
                    AboutReleasesRow(store: releaseStore, tint: .horizonBrand)
                    LabeledContent("App", value: "Horizon")
                    LabeledContent("Backend", value: "Shared family project")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel() }
                }
            }
            .onChange(of: notificationsEnabled) { _, enabled in
                if !enabled {
                    Task { await NotificationManager.sync(trips: [], reservations: [], dates: [], enabled: false) }
                }
            }
            .sheet(isPresented: $showTemplates) { PackingTemplatesView() }
            .sheet(isPresented: $showTravelers) { TravelerProfilesView() }
            .confirmDelete(item: $confirmingSignOut,
                           title: { _ in "Sign out of Horizon?" },
                           message: { _ in "You'll need to sign in again to see your plans." },
                           confirmLabel: "Sign Out",
                           action: { _ in Task { await auth.signOut() } })
        }
    }
}
