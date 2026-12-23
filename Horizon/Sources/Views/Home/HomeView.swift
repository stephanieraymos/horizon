import SwiftUI
import AppShellKit

/// The landing tab — a heartbeat across everything: the next trip and its
/// countdown, upcoming reservations, this week's dates, and the nearest
/// countdown milestone.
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
    /// Held by MainTabView so the Notes sheet survives a fold (horizon#9).
    @Environment(ShellContinuity.self) private var continuity
    /// Width of the page itself (not the screen), so a narrow Split View window or
    /// a sidebar-narrowed detail column stays single-column.
    @State private var availableWidth: CGFloat = 0

    @Environment(\.dynamicTypeSize) private var typeSize
    /// True when the sidebar shell hosts Home: it has its own Settings row, so the
    /// toolbar menu drops its Settings item.
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.verticalSizeClass) private var vSizeClass
    private var inSidebarShell: Bool { hSizeClass == .regular && vSizeClass == .regular }

    /// Two columns are for iPad / Mac widths only. The Duo's inner display (669pt)
    /// minus the sidebar column lands well under this, so it stays single-column.
    private var isWide: Bool { availableWidth >= 700 }

    private var hasLeft: Bool { !dashboard.upcomingReservations.isEmpty || !weekDates.isEmpty }
    private var hasRight: Bool { !comingUp.isEmpty }
    /// Only when both columns have something, and not at accessibility text sizes.
    private var useTwoColumns: Bool {
        isWide && hasLeft && hasRight && typeSize < .accessibility1
    }

    /// Last notification reschedule: `sync` wipes and re-adds every pending request,
    /// so it runs only when its inputs changed or after a while, not per remount.
    private static var lastNotificationSync: (key: String, at: Date)?

    private var notificationKey: String {
        [notificationsEnabled ? "1" : "0",
         trips.upcoming.map { "\($0.id)" }.joined(separator: ","),
         dashboard.upcomingReservations.map { "\($0.id)" }.joined(separator: ","),
         dates.upcoming.map { "\($0.id)" }.joined(separator: ","),
         allCountdowns.map { "\($0.id)" }.joined(separator: ",")].joined(separator: "|")
    }

    private func syncNotificationsIfNeeded() async {
        let key = notificationKey
        if let last = Self.lastNotificationSync, last.key == key,
           Date().timeIntervalSince(last.at) < 3600 { return }
        await NotificationManager.sync(trips: trips.upcoming,
                                       reservations: dashboard.upcomingReservations,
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
        ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let trip = heroTrip {
                        nextTripCard(trip)
                    }
                    if useTwoColumns {
                        // iPad / wide Mac windows: two columns instead of one
                        // stretched stack.
                        HStack(alignment: .top, spacing: 22) {
                            VStack(alignment: .leading, spacing: 22) {
                                if !dashboard.upcomingReservations.isEmpty { reservationsSection }
                                if !weekDates.isEmpty { datesSection }
                            }
                            .frame(maxWidth: .infinity, alignment: .top)
                            VStack(alignment: .leading, spacing: 22) {
                                if !comingUp.isEmpty { comingUpSection }
                            }
                            .frame(maxWidth: .infinity, alignment: .top)
                        }
                    } else {
                        if !dashboard.upcomingReservations.isEmpty {
                            reservationsSection
                        }
                        if !weekDates.isEmpty {
                            datesSection
                        }
                        if !comingUp.isEmpty {
                            comingUpSection
                        }
                    }
                    if isEmpty {
                        ContentUnavailableView(
                            "Nothing scheduled yet",
                            systemImage: "sparkles",
                            description: Text("Plan a trip or a date, or add a countdown — it'll show up here."))
                            .padding(.top, 40)
                    }
                }
                .padding()
                // Readable width: one column caps at 672 so the dashboard is not an
                // iPhone screen pulled wide; two columns get a wider cap.
                .frame(maxWidth: useTwoColumns ? 1100 : 672)
                .frame(maxWidth: .infinity)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
            .navigationTitle(greeting)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            continuity.openNote = nil
                            continuity.showsNotes = true
                        } label: { Label("Notes", systemImage: "note.text") }
                        if !inSidebarShell {
                            Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
        .sheet(isPresented: Binding(get: { continuity.showsNotes },
                                    set: { continuity.showsNotes = $0 })) { NotesTabView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .navigationDestination(item: openTrip) { TripDetailView(trip: $0, editsAboveShell: true) }
        .navigationDestination(item: openCountdown) { route in
            CountdownDetailView(event: route.event, isFromPeople: route.isFromPeople)
        }
        .navigationDestination(isPresented: continuity.showsAllCountdowns(in: .home)) {
            CountdownsView(pushKey: .home, nested: true)
        }
        .task {
            await trips.refreshIfStale()
            if dates.dates.isEmpty { await dates.load() }
            await events.refreshIfStale()
            await family.refreshIfStale()
            await tripMode.refreshIfStale()
            await dashboard.loadIfStale()
            await syncNotificationsIfNeeded()
        }
        .refreshable {
            await trips.load(joining: false); await dates.load(); await events.load(joining: false); await tripMode.load(joining: false); await dashboard.load()
        }
    }

    // MARK: Derived

    private var greeting: String {
        let name = family.currentMember?.name.split(separator: " ").first.map(String.init)
        return name.map { "Hi, \($0)" } ?? "Home"
    }

    private var nextTrip: Trip? { trips.upcoming.first }

    /// Trip Mode for today (horizon#22). `unknown` while anything it reads is loading or failed.
    private var tripModeAway: TripModeAway? { tripMode.state(trips: trips, family: family).away }

    /// While Trip Mode is on, the hero is the trip she is on, not the next one to leave.
    private var heroTrip: Trip? {
        if let away = tripModeAway, let trip = trips.trips.first(where: { $0.id.uuidString == away.tripID }) {
            return trip
        }
        return nextTrip
    }

    /// Dates scheduled within the next 7 days.
    private var weekDates: [DateNight] {
        let weekOut = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
        return dates.upcoming.filter { ($0.scheduledAt ?? .distantFuture).isOnOrBefore(weekOut) }
    }

    /// Everything counting down — the same list the Countdowns tab shows.
    private var allCountdowns: [Countdown] {
        CountdownBuilder.build(
            trips: trips.trips, events: events.events, birthdays: family.birthdayEvents,
            destinationName: { trips.destination(for: $0)?.name ?? $0.destination?.nilIfBlank },
            showBirthdays: showBirthdays, showHolidays: showHolidays)
    }

    /// The next four, minus the plan the hero card already shows. Replaces a
    /// "Birthdays" card and an "Events" card that each showed two — and the
    /// Events one was mostly the trip copies syncCountdown writes, so a trip in
    /// the hero card also appeared underneath it.
    private var comingUp: [Countdown] {
        Array(allCountdowns.filter { $0.trip?.id == nil || $0.trip?.id != heroTrip?.id }.prefix(4))
    }

    private var isEmpty: Bool {
        heroTrip == nil && dashboard.upcomingReservations.isEmpty && weekDates.isEmpty
            && comingUp.isEmpty
    }

    // MARK: Cards

    private func nextTripCard(_ trip: Trip) -> some View {
        Button { openTrip.wrappedValue = trip } label: {
            VStack(alignment: .leading, spacing: 0) {
                CoverImage(cover: trip.coverPhotoURL,
                           focus: UnitPoint(x: trip.coverFocusX, y: trip.coverFocusY)) {
                    LinearGradient(colors: [Theme.Colors.brand.opacity(0.7), Theme.Colors.brand.opacity(0.35)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .frame(height: 150)
                .frame(maxWidth: .infinity)
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trip.name).font(.title3.bold()).foregroundStyle(.white)
                        if let dest = trips.destination(for: trip)?.name ?? trip.destination {
                            Text(dest).font(.subheadline).foregroundStyle(.white.opacity(0.9))
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.55)],
                                               startPoint: .top, endPoint: .bottom))
                }

                HStack {
                    if let away = tripModeAway, away.tripID == trip.id.uuidString {
                        Label("Day \(away.dayNumber) of \(away.totalDays)", systemImage: "airplane.departure")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.Colors.brand)
                            .contentTransition(.numericText())
                            .accessibilityLabel("Trip Mode on, day \(away.dayNumber) of \(away.totalDays)")
                    } else {
                        Label(tripCountdownText(trip), systemImage: "timer")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.Colors.brand)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .padding(12)
            }
            .background(Color(.secondarySystemGroupedBackground))
            // Clip the whole card (cover, dark text overlay, and background) to one
            // rounded shape so the cover's corners match the card instead of the
            // square-cornered image poking past the rounded background.
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    private func tripCountdownText(_ trip: Trip) -> String {
        guard let depart = trip.departDate else { return "Someday" }
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()),
                                      to: cal.startOfDay(for: depart)).day ?? 0
        if days > 1 { return "\(trip.name) in \(days) days" }
        if days == 1 { return "Tomorrow!" }
        if days == 0 { return "Today!" }
        // Trip has departed — show return countdown if available.
        if let ret = trip.returnDate {
            let back = cal.dateComponents([.day], from: cal.startOfDay(for: Date()),
                                          to: cal.startOfDay(for: ret)).day ?? 0
            if back >= 0 { return back == 0 ? "Back today" : "Home in \(back) day\(back == 1 ? "" : "s")" }
        }
        return "Happening now"
    }

    private var reservationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Upcoming").font(.headline)
            ForEach(dashboard.upcomingReservations) { res in
                HStack(spacing: 12) {
                    Image(systemName: res.type.systemImage)
                        .foregroundStyle(Theme.Colors.brand).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(res.title.isEmpty ? res.type.label : res.title).font(.subheadline.weight(.medium))
                        if let name = trips.trips.first(where: { $0.id == res.tripID })?.name {
                            Text(name).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let start = res.startAt {
                        Text(start, format: .dateTime.month(.abbreviated).day().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var datesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("This week's dates").font(.headline)
            ForEach(weekDates) { d in
                HStack(spacing: 12) {
                    Image(systemName: "heart.fill").foregroundStyle(.pink).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.title).font(.subheadline.weight(.medium))
                        if let loc = d.primaryLocationName {
                            Text(loc).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let when = d.scheduledAt {
                        Text(when, format: .dateTime.weekday().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var comingUpSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Coming up", systemImage: "hourglass")
                    .font(.headline).foregroundStyle(Theme.Colors.brand)
                Spacer()
                // A push held in `ShellContinuity`, not a NavigationLink, so a fold
                // pushes the list (and whatever it opened) again (horizon#9).
                Button { continuity.showsAllCountdowns(in: .home).wrappedValue = true } label: {
                    Text("See all").font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderless)
            }
            ForEach(comingUp) { item in
                Button { open(item) } label: { CountdownRow(item: item, showsChevron: true) }
                    .buttonStyle(.plain)
                if item.id != comingUp.last?.id { Divider() }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    /// A plan opens; a countdown or a People birthday opens its detail — the
    /// live clock, the time and the note.
    private func open(_ item: Countdown) {
        switch item.source {
        case .plan(let trip):                       openTrip.wrappedValue = trip
        case .countdown(let e):                     openCountdown.wrappedValue = .countdown(e)
        case .birthday(let e):                      openCountdown.wrappedValue = .birthday(e)
        }
    }
}
