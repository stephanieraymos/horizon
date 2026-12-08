import SwiftUI
import AppShellKit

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
    /// What is open inside a tab, kept here so a shell swap (fold/unfold) does not
    /// drop it along with the tab's own view tree (horizon#9).
    @State private var continuity = ShellContinuity()

    /// Any window that is regular in BOTH directions gets the sidebar shell (iPad,
    /// Mac, and the iPhone Duo's inner display, which is a PHONE idiom at
    /// regular x regular). Everything else is the AppShellKit tab bar. Size classes
    /// only, never idiom or UIScreen: AppShellKit forces the phone tab bar for any
    /// phone-idiom device (a Duo `UITabBarItem` crash workaround), so a wide phone
    /// would otherwise get one stretched column. The sidebar shell is a
    /// `NavigationSplitView`, not a `TabView`, so it avoids those crashes; the fold
    /// itself is UNVERIFIED (needs a real Duo). Mirrors Canopy's `usesSidebar`.
    private var usesSidebar: Bool {
        hSizeClass == .regular && vSizeClass == .regular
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
        .sheet(item: $continuity.editor, onDismiss: { continuity.editorDidDismiss() }) {
            ShellEditorView(editor: $0)
        }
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
    var editor: ShellEditor?
    /// Bumped when the root editor sheet has finished closing, so a pushed screen
    /// can pop after its item was deleted from the editor (a pop issued while the
    /// sheet is still animating away can be dropped).
    private(set) var editorDismissals = 0
    /// The plan or countdown pushed from a tab root (Home, Countdowns), so a fold
    /// pushes it again on the new shell and an editor opened from it has its
    /// screen back underneath when it closes.
    var pushes: [HorizonTab: ShellPush] = [:]

    /// Opens `kind` unless an editor is already up: a second request must not
    /// replace (and so discard) the draft on screen. Returns whether it opened.
    @discardableResult
    func present(_ kind: ShellEditor.Kind) -> Bool {
        guard editor == nil else { return false }
        editor = ShellEditor(kind: kind)
        return true
    }

    func editorDidDismiss() { editorDismissals += 1 }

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
}

/// What a tab root has pushed (see `ShellContinuity.pushes`).
enum ShellPush: Hashable {
    case trip(Trip)
    case countdown(CountdownRoute)
}

/// One editor request for `ShellContinuity.editor`. Its id is minted once per
/// request, so re-rendering `MainTabView` (as a fold does) keeps the same sheet.
struct ShellEditor: Identifiable {
    enum Kind {
        /// A new plan, built once the family id is known (the sheet shows a
        /// loading line until then, as the in-tab sheets did).
        case newTrip((UUID) -> Trip)
        case editTrip(Trip)
        case event(existing: FamilyEvent?, prefillTitle: String? = nil, prefillDate: Date? = nil)
    }
    let id = UUID()
    let kind: Kind
}

/// The sheet content for a `ShellEditor`.
struct ShellEditorView: View {
    let editor: ShellEditor
    @Environment(FamilyStore.self) private var family

    var body: some View {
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
        }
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
            continuity.present(make(value))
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
    @Environment(AuthStore.self) private var authStore
    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss
    @State private var showTemplates = false
    @State private var showTravelers = false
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
                    LabeledContent("Signed in as", value: authStore.userEmail ?? "—")
                    if let member = family.currentMember {
                        LabeledContent("Member", value: member.name)
                    }
                    Button("Sign Out", role: .destructive) {
                        Task { await authStore.signOut() }
                    }
                }
                Section {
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
        }
    }
}
