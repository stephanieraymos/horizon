import SwiftUI
import AppShellKit

/// The landing tab, Layout A (redesign H1): a hero for the plan she is on or the next one,
/// what comes before it, one agenda of everything upcoming (plans, bookings, dates,
/// countdowns) with filter chips, and a Looking back rail.
struct HomeView: View {
    @Environment(TripsStore.self) private var trips
    @Environment(DateNightsStore.self) private var dates
    @Environment(EventsStore.self) private var events
    @Environment(FamilyStore.self) private var family
    @Environment(DashboardStore.self) private var dashboard
    @Environment(TripModeStore.self) private var tripMode
    @AppStorage("notifications.enabled") private var notificationsEnabled = true
    @AppStorage("events.showBirthdays") private var showBirthdays = true
    @AppStorage("events.showHolidays") private var showHolidays = true

    /// The pushed plan / countdown live in `ShellContinuity`, so a fold pushes
    /// them again and an editor opened from them (above the shell) keeps its
    /// screen underneath (horizon#9).
    private var openTrip: Binding<Trip?> { continuity.pushedTrip(in: .home) }
    private var openCountdown: Binding<CountdownRoute?> { continuity.pushedCountdown(in: .home) }
    @State private var showSettings = false
    @State private var filter: HomeAgendaFilter = .all
    @State private var editingDate: DateNight?
    /// H2 read views: a booking or a date opened from a row. Edit hands off to the editor once
    /// the read sheet has closed (`pendingEdit*`, opened from its `onDismiss`).
    @State private var viewingBooking: HomeBookingContext?
    @State private var editingBooking: HomeBookingContext?
    @State private var pendingBookingEdit: HomeBookingContext?
    @State private var viewingDate: DateNight?
    @State private var pendingDateEdit: DateNight?
    /// One store per plan Home has touched (bookings' edit/delete, ticked to-dos).
    @State private var tripStores = HomeTripStores()
    @State private var ticking: Set<UUID> = []
    /// The to-do just ticked, offered an Undo for 6 s.
    @State private var undoable: HomeDoNextItem?
    @State private var undoTask: Task<Void, Never>?
    /// A booking or to-do changed from Home: reload the dashboard when its sheet closes.
    @State private var dashboardDirty = false
    @State private var creatingDate = false
    @State private var creatingCountdown = false
    @State private var newPlanKind: PlanKind?
    /// Held by MainTabView so the Notes sheet survives a fold (horizon#9).
    @Environment(ShellContinuity.self) private var continuity
    /// Width of the page itself (not the screen), so a narrow Split View window or
    /// a sidebar-narrowed detail column stays single-column.
    @State private var availableWidth: CGFloat = 0

    @Environment(\.dynamicTypeSize) private var typeSize
    /// True when the sidebar shell hosts Home: it has its own Settings row, so the
    /// toolbar menu drops its Settings item. Set by the shell itself, not inferred from size
    /// classes: the unfolded Duo is regular x regular but gets the tab bar shell.
    @Environment(\.inSidebarShell) private var inSidebarShell

    /// Reminders were scheduled for the nearest six bookings when Home read six; keep that
    /// (iOS holds 64 pending requests) now that the dashboard loads more for the agenda.
    private static let notificationReservationCap = 6

    /// Last notification reschedule: `sync` wipes and re-adds every pending request,
    /// so it runs only when its inputs changed or after a while, not per remount.
    private static var lastNotificationSync: (key: String, at: Date)?

    private var notificationKey: String {
        [notificationsEnabled ? "1" : "0",
         trips.upcoming.map { "\($0.id)" }.joined(separator: ","),
         notificationReservations.map { "\($0.id)" }.joined(separator: ","),
         dates.upcoming.map { "\($0.id)" }.joined(separator: ","),
         allCountdowns.map { "\($0.id)" }.joined(separator: ",")].joined(separator: "|")
    }

    private func syncNotificationsIfNeeded() async {
        let key = notificationKey
        if let last = Self.lastNotificationSync, last.key == key,
           Date().timeIntervalSince(last.at) < 3600 { return }
        await NotificationManager.sync(trips: trips.upcoming,
                                       reservations: notificationReservations,
                                       dates: dates.upcoming,
                                       countdowns: allCountdowns,
                                       enabled: notificationsEnabled)
        // Stamped after the await so a cancelled or failed sync is retried.
        Self.lastNotificationSync = (key, Date())
    }




    // AppShell owns the NavigationStack for this tab; this root is bare. Trip
    // pushes go through `openTrip` + .navigationDestination(item:) so no path
    // binding (which the shared shell doesn't expose) is needed.
    var body: some View {
        let model = agendaModel
        let state = loadState(model: model)
        // Wide and loaded: two columns that scroll on their own, so the agenda starts at the very
        // top and neither side scrolls away to leave half the page blank (unfolded Duo, iPad).
        let columns = state == .loaded && useTwoColumns(model)
        // One stable container: the sheets, task and width reading below survive the layout switch.
        ZStack {
            if columns { wideColumns(model) } else { singleColumn(model, state: state) }
        }
        .background(Theme.Colors.background)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .navigationTitle(greeting)
        // Two columns draw the greeting in the left one. The title stays set (it names Back on a
        // pushed screen) but takes no large-title band above the agenda.
        .navigationBarTitleDisplayMode(columns ? .inline : .automatic)
        .toolbar {
            if columns {
                ToolbarItem(placement: .principal) {
                    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    continuity.openNote = nil
                    continuity.showsNotes = true
                } label: { Label("Notes", systemImage: "note.text").labelStyle(.iconOnly) }
                .accessibilityLabel("Notes")
            }
            // The sidebar shell has its own Settings row.
            if !inSidebarShell {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly) }
                        .accessibilityLabel("Settings")
                }
            }
        }
        // In the sidebar shell the shell itself presents Notes (its row opens it from any tab).
        .sheet(isPresented: Binding(get: { !inSidebarShell && continuity.showsNotes },
                                    set: { continuity.showsNotes = $0 })) { NotesTabView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .navigationDestination(item: openTrip) { TripDetailView(trip: $0, editsAboveShell: true) }
        .navigationDestination(item: openCountdown) { route in
            CountdownDetailView(event: route.event, isFromPeople: route.isFromPeople)
        }
        .navigationDestination(isPresented: continuity.showsAllCountdowns(in: .home)) {
            CountdownsView(pushKey: .home, nested: true)
        }
        // Editors open above the shell so a fold keeps the draft (horizon#9).
        .foldSafeSheet(item: $editingDate, aboveShell: true) { DateNightEditView(existing: $0) }
        .foldSafeSheet(item: $viewingDate, aboveShell: true, onDismiss: openPendingDateEdit) { date in
            DateDetailView(date: date, onEdit: {
                pendingDateEdit = date
                viewingDate = nil
            })
        }
        .foldSafeSheet(item: $viewingBooking, aboveShell: true, onDismiss: openPendingBookingEdit) { ctx in
            HomeBookingSheet(
                context: ctx, store: tripStores.store(for: ctx.trip.id, member: family.currentMember),
                onEdit: { fresh in
                    pendingBookingEdit = HomeBookingContext(reservation: fresh, trip: ctx.trip)
                    viewingBooking = nil
                },
                onDeleted: { dashboardDirty = true },
                onOpenTrip: { openTrip.wrappedValue = ctx.trip })
        }
        // The dashboard reloads when the EDITOR closes (saved or not), not when the read sheet did.
        .foldSafeSheet(item: $editingBooking, aboveShell: true, onDismiss: { dashboardDirty = true }) { ctx in
            ReservationEditView(reservation: ctx.reservation)
                .environment(tripStores.store(for: ctx.trip.id, member: family.currentMember))
        }
        .foldSafeSheet(isPresented: $creatingDate, aboveShell: true) { DateNightEditView(existing: nil) }
        .editorAboveShell($creatingCountdown) { .event(existing: nil) }
        .editorAboveShell($newPlanKind) { k in .newTrip { Trip(familyID: $0, name: "", kind: k) } }
        .task {
            await trips.refreshIfStale()
            if dates.dates.isEmpty { await dates.load() }
            await events.refreshIfStale()
            await family.refreshIfStale()
            await tripMode.refreshIfStale()
            syncDoNextScope()
            await dashboard.loadIfStale()
            await syncNotificationsIfNeeded()
        }
        .refreshable { await reload() }
        // A booking edited or deleted from here changed the rows the agenda reads.
        .onChange(of: continuity.editorDismissals) { _, _ in
            guard dashboardDirty else { return }
            dashboardDirty = false
            Task { await dashboard.load(joining: false) }
        }
    }

    private func reload() async {
        await trips.load(joining: false); await dates.load(); await events.load(joining: false)
        await tripMode.load(joining: false)
        syncDoNextScope()
        await dashboard.load()
        if let hero = agendaModel.hero, hero.kind.isTravel {
            await dashboard.loadPacking(tripID: hero.id, force: true)
        }
    }

    /// Tells the dashboard which plans' to-dos to read (the upcoming ones).
    private func syncDoNextScope() {
        dashboard.setTodoScope(HomeDoNext.scopeTripIDs(
            trips: trips.trips, todayOrd: CountdownWording.ordinal(of: Date())))
    }

    // MARK: Content

    /// Narrow, folded, accessibility sizes, and every loading / empty / failed state.
    private func singleColumn(_ model: HomeAgendaModel, state: LoadState) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                dateLine
                // Q2: one shared entry point; the empty state and the sections keep their own add buttons.
                if state == .loaded { quickAddRow }
                LoadStateView(state: state, retry: { Task { await reload() } }, empty: { emptyState(model) }) {
                    if state == .loading { skeleton } else { content(model) }
                }
            }
            .padding()
            // Readable width: one column caps at 672 so the dashboard is not an
            // iPhone screen pulled wide.
            .frame(maxWidth: HomeLayout.singleColumnMax)
            // Exactly the width offered: one over-wide child must not widen (and so re-centre and clip)
            // the whole page at accessibility sizes (redesign D1). Not `containerRelativeFrame`: that
            // is the full container width, side safe areas included, so on the unfolded Duo the page was
            // wider than the space beside the trailing strip and its left edge was cut off.
            .frame(minWidth: 0, maxWidth: .infinity)
        }
    }

    /// Left: greeting, date, Add, the hero and the other cards. Right: the agenda. Each column
    /// scrolls on its own; `.refreshable` on the page reaches both.
    private func wideColumns(_ model: HomeAgendaModel) -> some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(greeting).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    dateLine
                    quickAddRow
                    bookingsWarning
                    left(model)
                    lookingBack(model)
                }
                .padding(.vertical)
                .padding(.leading)
                .padding(.trailing, 11)
                .frame(minWidth: 0, maxWidth: .infinity)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) { agenda(model) }
                    .padding(.vertical)
                    .padding(.leading, 11)
                    .padding(.trailing)
                    .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
        .frame(maxWidth: HomeLayout.doubleColumnMax)
        .frame(minWidth: 0, maxWidth: .infinity)
    }

    private var dateLine: some View {
        Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
            .font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var bookingsWarning: some View {
        if dashboard.loadError != nil {
            // Bookings failed, the rest is fine: say so instead of silently omitting them.
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Couldn't load your bookings.").font(.subheadline)
                Spacer(minLength: 0)
                Button("Try again") { Task { await dashboard.load() } }
                    .buttonStyle(.borderless).font(.subheadline.weight(.semibold))
            }
            .padding(Theme.Spacing.m)
            .horizonCard()
        }
    }

    @ViewBuilder
    private func content(_ model: HomeAgendaModel) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            bookingsWarning
            if model.isEmpty {
                // Nothing upcoming (there is a past, or the months and years to look back on).
                quietCard
                lookingBack(model)
            } else {
                left(model)
                agenda(model)
                lookingBack(model)
            }
        }
    }

    @ViewBuilder
    private func left(_ model: HomeAgendaModel) -> some View {
        if let hero = model.hero {
            HomeHero(trip: hero, tripModeAway: tripModeAway) { openTrip.wrappedValue = hero }
            if tripModeAway?.tripID == hero.id.uuidString {
                HomeTripModeSection(
                    trip: hero,
                    today: HomeTodayBookings.select(dashboard.upcomingReservations, tripID: hero.id,
                                                    todayOrd: model.todayOrdinal),
                    openBooking: { openBooking($0, in: hero) })
            }
        }
        if let before = model.beforeThat { HomeBeforeThat(item: before, open: open, openPlan: openPlan) }
        doNextSection(model)
    }

    @ViewBuilder
    private func doNextSection(_ model: HomeAgendaModel) -> some View {
        let doNext = HomeDoNext.build(todos: dashboard.openTodos, trips: trips.trips, todayOrd: model.todayOrdinal)
        if !doNext.items.isEmpty || undoable != nil {
            HomeDoNextCard(doNext: doNext, ticking: ticking, undoable: undoable, tick: tick, undo: undoTick,
                           openPlan: { id in
                               if let t = trips.trips.first(where: { $0.id == id }) { openTrip.wrappedValue = t }
                           })
        } else if dashboard.todosFailed && !dashboard.hasLoadedTodos {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Couldn't load your to-dos.").font(.subheadline)
                Spacer(minLength: 0)
                Button("Try again") { Task { await dashboard.load() } }
                    .buttonStyle(.borderless).font(.subheadline.weight(.semibold))
            }
            .padding(Theme.Spacing.m)
            .horizonCard()
        }
    }

    @ViewBuilder
    private func agenda(_ model: HomeAgendaModel) -> some View {
        if !model.items.isEmpty {
            HomeAgenda(model: model, filter: $filter, open: open, openPlan: openPlan,
                       showAllCountdowns: { continuity.showsAllCountdowns(in: .home).wrappedValue = true })
        }
    }

    private func lookingBack(_ model: HomeAgendaModel) -> some View {
        LookingBack(data: model.lookingBack, todayOrdinal: model.todayOrdinal) { openTrip.wrappedValue = $0 }
    }

    /// Every row opens something: a plan, a booking's read view, a date's read view, or a
    /// countdown or birthday detail. Edit lives inside the read views.
    private func open(_ item: HomeAgendaItem) {
        switch item.target {
        case .trip(let trip):            openTrip.wrappedValue = trip
        case .booking(let res, let trip): openBooking(res, in: trip)
        case .countdown(let route):      openCountdown.wrappedValue = route
        case .date(let date):            viewingDate = date
        }
    }

    /// A booking row's second destination, from its context menu.
    private func openPlan(_ item: HomeAgendaItem) {
        switch item.target {
        case .booking(_, let trip), .trip(let trip): openTrip.wrappedValue = trip
        default: break
        }
    }

    private func openBooking(_ reservation: Reservation, in trip: Trip) {
        viewingBooking = HomeBookingContext(reservation: reservation, trip: trip)
    }

    /// Ticks an open to-do through the plan's own store (`toggleTodo`: optimistic, put back and
    /// reported on a failed write), then mirrors the result into the dashboard rows.
    private func tick(_ item: HomeDoNextItem) {
        guard !ticking.contains(item.id) else { return }
        ticking.insert(item.id)
        let todo = item.todo
        let store = tripStores.store(for: item.tripID, member: family.currentMember)
        Task {
            // toggleTodo acts on the store's own copy of the row; seed it when the plan is not loaded.
            if !store.todos.contains(where: { $0.id == todo.id }) { store.todos.append(todo) }
            dashboard.noteTodo(todo, done: true)
            await store.toggleTodo(todo)
            if store.todos.first(where: { $0.id == todo.id })?.done != true {
                dashboard.noteTodo(todo, done: false)   // the write failed and was put back
            } else {
                dashboard.noteTodoWritten(todo)
                offerUndo(item)
            }
            ticking.remove(item.id)
        }
    }

    private func offerUndo(_ item: HomeDoNextItem) {
        undoTask?.cancel()
        undoable = item
        undoTask = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            undoable = nil
        }
    }

    /// Puts the just-ticked to-do back through the plan's store (reported there if it fails).
    private func undoTick() {
        guard let item = undoable else { return }
        undoTask?.cancel()
        undoable = nil
        let store = tripStores.store(for: item.tripID, member: family.currentMember)
        Task {
            guard let current = store.todos.first(where: { $0.id == item.todo.id }), current.done else { return }
            await store.toggleTodo(current)
            if store.todos.first(where: { $0.id == item.todo.id })?.done == false {
                dashboard.noteTodo(item.todo, done: false)
            }
        }
    }

    /// After a read sheet closes: open the editor it handed off to, and refresh what changed.
    private func openPendingBookingEdit() {
        if let ctx = pendingBookingEdit {
            pendingBookingEdit = nil
            editingBooking = ctx
        }
    }

    private func openPendingDateEdit() {
        if let d = pendingDateEdit {
            pendingDateEdit = nil
            editingDate = d
        }
    }

    // MARK: States

    private var skeleton: some View {
        VStack(spacing: Theme.Spacing.s) {
            ForEach(0..<3, id: \.self) { i in
                VStack(alignment: .leading, spacing: 8) {
                    Text("Placeholder title").font(.headline)
                    Text("Placeholder detail text").font(.subheadline)
                    if i == 0 { Text("Placeholder detail").font(.subheadline) }
                }
                .frame(maxWidth: .infinity, minHeight: i == 0 ? 160 : 80, alignment: .leading)
                .padding(Theme.Spacing.m)
                .horizonCard()
            }
        }
    }

    private var canEdit: Bool { family.currentMember?.role == .admin }

    /// A compact "Add" menu under the date (the toolbar already holds Notes and Settings, so it is
    /// not a third trailing item). Every choice opens the editor Home already had, above the shell.
    private var quickAddRow: some View {
        Menu {
            Button("New trip", systemImage: PlanKind.trip.systemImage) { newPlanKind = .trip }
            Menu("New plan", systemImage: "calendar.badge.plus") {
                ForEach(PlanKind.allCases.filter { $0 != .trip }) { kind in
                    Button(kind.label, systemImage: kind.systemImage) { newPlanKind = kind }
                }
            }
            Button("New date night", systemImage: "heart") { creatingDate = true }
            if canEdit {
                Button("New countdown, birthday or event", systemImage: "hourglass") { creatingCountdown = true }
            }
        } label: {
            Label("Add", systemImage: "plus.circle.fill")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .tint(Theme.Colors.brand)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Add a plan, date or countdown")
    }

    private var addButtons: some View {
        VStack(spacing: Theme.Spacing.s) {
            Button { newPlanKind = .trip } label: { Label("Plan a trip", systemImage: "airplane") }
                .buttonStyle(HorizonPrimaryButtonStyle())
            Button { creatingDate = true } label: { Label("Add a date", systemImage: "heart") }
                .buttonStyle(.bordered).tint(DataKind.date.color)
            if canEdit {
                Button { creatingCountdown = true } label: { Label("Add a countdown", systemImage: "hourglass") }
                    .buttonStyle(.bordered).tint(DataKind.countdown.color)
            }
        }
    }

    /// Nothing at all, ever: no plans, dates, countdowns or past trips.
    private func emptyState(_ model: HomeAgendaModel) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            EmptyStateCard(kind: .itinerary, title: "Nothing scheduled yet",
                           message: "Plan a trip or a date, or add a countdown. It shows up here with its countdown.") {
                addButtons
            }
            lookingBack(model)
        }
    }

    /// Something exists, but nothing is ahead.
    private var quietCard: some View {
        EmptyStateCard(kind: .itinerary, title: "Nothing coming up",
                       message: "Nothing is planned from here on. Start something, or look back below.") {
            addButtons
        }
    }

    /// Unknown is not empty: until trips and countdowns have loaded once it is loading (or failed, if a
    /// load errored); after that a refresh that fails keeps what is shown.
    private func loadState(model: HomeAgendaModel) -> LoadState {
        #if DEBUG
        if let forced = DemoMode.forcedLoadState { return forced }
        #endif
        let eventsFailed = events.error != nil && events.lastLoadFailure != nil
        if !(trips.hasLoaded && events.hasLoaded) {
            if trips.loadError != nil || eventsFailed {
                return .failed(trips.loadError ?? events.error ?? "Couldn't load Home.")
            }
            return .loading
        }
        if model.isEmpty {
            if !dashboard.hasLoaded {
                return dashboard.loadError.map { .failed($0) } ?? .loading
            }
            return model.lookingBack.hasAnything || hasPastActivity ? .loaded : .empty
        }
        return .loaded
    }

    /// Dates she has had, so a quiet Home with history is "nothing coming up", not "nothing yet".
    private var hasPastActivity: Bool { !dates.past.isEmpty }

    // MARK: Derived

    private func useTwoColumns(_ model: HomeAgendaModel) -> Bool {
        HomeLayout.usesTwoColumns(width: availableWidth, typeSize: typeSize)
            && !model.isEmpty && (model.hero != nil || model.beforeThat != nil) && !model.items.isEmpty
    }

    private var greeting: String {
        let name = family.currentMember?.name.split(separator: " ").first.map(String.init)
        return name.map { "Hi, \($0)" } ?? "Home"
    }

    private var notificationReservations: [Reservation] {
        Array(dashboard.upcomingReservations.prefix(Self.notificationReservationCap))
    }

    /// Trip Mode for today (horizon#22). `unknown` while anything it reads is loading or failed.
    private var tripModeAway: TripModeAway? { tripMode.state(trips: trips, family: family).away }

    /// Everything counting down — the same list the Countdowns tab shows.
    private var allCountdowns: [Countdown] {
        CountdownBuilder.build(
            trips: trips.trips, events: events.events, birthdays: family.birthdayEvents,
            destinationName: { trips.destination(for: $0)?.name ?? $0.destination?.nilIfBlank },
            showBirthdays: showBirthdays, showHolidays: showHolidays)
    }

    private var agendaModel: HomeAgendaModel {
        HomeAgendaModel.build(.init(
            trips: trips.trips, countdowns: allCountdowns,
            reservations: dashboard.upcomingReservations, dates: dates.upcoming,
            tripModeTripID: tripModeAway.flatMap { UUID(uuidString: $0.tripID) }))
    }
}
