import SwiftUI
import AppShellKit

/// Everything counting down, in one place: pure countdowns (anniversaries,
/// holidays, a race), People birthdays, and the trips and events you're planning.
///
/// A plan's countdown is the plan itself — tapping it opens the trip or party.
/// Before this, countdowns shared the Events board with trips under an
/// All/Trips/Countdowns picker, every dated trip appeared there twice, and Home
/// showed only the next two. See `Countdown` for how the sources are merged.
///
/// A bare root: as a tab, AppShell owns the NavigationStack; pushed from Home's
/// "See all" it rides Home's. So plan rows use `NavigationLink { … }` (not a
/// value-based destination, which only works reliably at a stack root), and the
/// plan created from "Plan something around it" opens in a sheet.
struct CountdownsView: View {
    @Environment(TripsStore.self) private var trips
    @Environment(EventsStore.self) private var events
    @Environment(FamilyStore.self) private var family
    // Shared with the Plans board's old chips so a choice made there carries over.
    @AppStorage("events.showBirthdays") private var showBirthdays = true
    @AppStorage("events.showHolidays") private var showHolidays = true
    @AppStorage("countdowns.showPeriods") private var showPeriods = true

    @State private var filter: Filter = .all
    @State private var editing: FamilyEvent?
    @State private var isCreatingCountdown = false
    @State private var newKind: PlanKind?
    @State private var planFrom: FamilyEvent?
    @State private var openedTrip: Trip?
    @State private var localTrip: Trip?
    @State private var localCountdown: CountdownRoute?
    @Environment(ShellContinuity.self) private var continuity: ShellContinuity?
    /// As a tab root (`pushKey` set) the pushed plan / countdown live in
    /// `ShellContinuity`, so a fold pushes them again and an editor opened from
    /// them keeps its screen (horizon#9). Pushed from Home's "See all" it is
    /// `pushKey: .home, nested: true`: its pushes are one level below Home's.
    var pushKey: HorizonTab? = nil
    var nested = false

    private var pushedTrip: Binding<Trip?> {
        if let pushKey, let continuity {
            return nested ? continuity.nestedTrip(in: pushKey) : continuity.pushedTrip(in: pushKey)
        }
        return $localTrip
    }
    private var pushedCountdown: Binding<CountdownRoute?> {
        if let pushKey, let continuity {
            return nested ? continuity.nestedCountdown(in: pushKey) : continuity.pushedCountdown(in: pushKey)
        }
        return $localCountdown
    }
    @State private var showPast = false
    @State private var search = ""
    /// The countdown waiting on "Delete?" (swipe and context menu both set it).
    @State private var deleting: FamilyEvent?

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", countdowns = "Countdowns", trips = "Trips", events = "Events"
        var id: String { rawValue }
    }

    private var canEdit: Bool { family.currentMember?.role == .admin }

    private var everything: [Countdown] {
        CountdownBuilder.build(
            trips: trips.trips, events: events.events, birthdays: family.birthdayEvents,
            destinationName: { trips.destination(for: $0)?.name ?? $0.destination?.nilIfBlank },
            showBirthdays: showBirthdays, showHolidays: showHolidays)
    }

    private var shown: [Countdown] {
        switch filter {
        case .all:        return everything
        case .countdowns: return everything.filter { $0.category == .countdowns }
        case .trips:      return everything.filter { $0.category == .trips }
        case .events:     return everything.filter { $0.category == .events }
        }
    }

    private func matchesSearch(_ c: Countdown) -> Bool {
        let s = search.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return true }
        return [c.title, c.detail ?? "", c.badge].contains { $0.localizedCaseInsensitiveContains(s) }
    }

    var body: some View {
        let items = shown.filter(matchesSearch)
        VStack(spacing: 0) {
            // Kept above the list even when the filter matches nothing, so the
            // control that emptied it is always there to undo it.
            Picker("Show", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 10)

            // Loading, failed and empty are three screens; unknown is never empty.
            // Past countdowns keep the list up even when nothing is ahead —
            // the empty state would otherwise leave them unreachable.
            let state = loadState(isEmpty: items.isEmpty && pastCountdowns.isEmpty && search.isEmpty)
            LoadStateView(state: state, retry: reload, empty: { emptyState }) {
                if state == .loading {
                    ScrollView { SkeletonCards() }.scrollDisabled(true)
                } else if items.isEmpty && pastCountdowns.isEmpty {
                    ContentUnavailableView.search
                } else {
                    list(items)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .confirmDelete(item: $deleting,
                       title: { "Delete \"\($0.title)\"?" },
                       message: { _ in "This countdown is removed for everyone in the family." },
                       action: { e in Task { await events.delete(e) } })
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .background(FamilyPalette.groundGrouped)
        .navigationTitle("Countdowns")
        .searchable(text: $search, prompt: "Search countdowns")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Toggle(isOn: $showBirthdays) { Label("Birthdays from People", systemImage: "birthday.cake") }
                    Toggle(isOn: $showHolidays) { Label("Holidays", systemImage: "star") }
                    Toggle(isOn: $showPeriods) { Label("This month & year", systemImage: "chart.bar.fill") }
                } label: {
                    Label("Show", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if canEdit {
                        Button { isCreatingCountdown = true } label: {
                            Label("New Countdown", systemImage: "hourglass")
                        }
                        Divider()
                    }
                    ForEach(PlanKind.allCases) { k in
                        Button { newKind = k } label: { Label("New \(k.label)", systemImage: k.systemImage) }
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
        }
        // Editors open above the shell so a fold keeps the draft (horizon#9).
        .editorAboveShell($isCreatingCountdown) { .event(existing: nil) }
        .editorAboveShell($editing) { .event(existing: $0) }
        .editorAboveShell($newKind) { k in .newTrip { Trip(familyID: $0, name: "", kind: k) } }
        // Above the shell, so a fold keeps the plan and anything open in it (horizon#9).
        .foldSafeSheet(item: $openedTrip, aboveShell: true) { trip in
            NavigationStack { TripDetailView(trip: trip) }
        }
        .eventActions(event: $planFrom, allowLinkEdit: false, sheetsAboveShell: true,
                      onOpenTrip: { openedTrip = $0 })
        .task {
            await trips.refreshIfStale()
            await events.refreshIfStale()
            await family.refreshIfStale()
        }
    }

    // MARK: - Load state

    /// Unknown is not empty: until BOTH stores have loaded once the screen is loading (or failed, if a
    /// load errored); after that a refresh that fails keeps what is shown.
    private func loadState(isEmpty: Bool) -> LoadState {
        #if DEBUG
        if let forced = DemoMode.forcedLoadState { return forced }
        #endif
        if !(trips.hasLoaded && events.hasLoaded) {
            if trips.lastLoadFailure != nil || events.lastLoadFailure != nil {
                return .failed(trips.loadError ?? events.error ?? "Couldn't load your countdowns.")
            }
            return .loading
        }
        return isEmpty ? .empty : .loaded
    }

    private func reload() {
        Task {
            await trips.load(joining: false)
            await events.load(joining: false)
            await family.refreshIfStale()
        }
    }

    // MARK: - List

    private struct Bucket: Identifiable {
        let id: String
        let title: String
        let items: [Countdown]
    }

    /// The next one gets the hero card; the rest fall into time buckets.
    private func buckets(_ items: [Countdown]) -> [Bucket] {
        var now: [Countdown] = [], today: [Countdown] = [], week: [Countdown] = []
        var month: [Countdown] = [], later: [Countdown] = []
        for i in items {
            if i.isHappeningNow { now.append(i) }
            else if i.daysAway == 0 { today.append(i) }
            else if i.daysAway <= 7 { week.append(i) }
            else if i.daysAway <= 31 { month.append(i) }
            else { later.append(i) }
        }
        return [Bucket(id: "now", title: "Under way", items: now),
                Bucket(id: "today", title: "Today", items: today),
                Bucket(id: "week", title: "This week", items: week),
                Bucket(id: "month", title: "This month", items: month),
                Bucket(id: "later", title: "Later", items: later)]
            .filter { !$0.items.isEmpty }
    }

    private func list(_ items: [Countdown]) -> some View {
        List {
            if let next = items.first {
                Section {
                    card(next, large: true)
                } header: {
                    Text("Next up")
                }
            }
            if showPeriods && filter == .all && search.trimmingCharacters(in: .whitespaces).isEmpty {
                Section("Month & year") {
                    PeriodCard(period: .month).cardRow()
                    PeriodCard(period: .year).cardRow()
                }
            }
            ForEach(buckets(Array(items.dropFirst()))) { bucket in
                Section(bucket.title) {
                    ForEach(bucket.items) { card($0, large: false) }
                }
            }
            if !pastCountdowns.isEmpty {
                pastSection
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable { await trips.load(joining: false); await events.load(joining: false) }
        .navigationDestination(item: pushedTrip) {
            TripDetailView(trip: $0, editsAboveShell: pushKey != nil)
        }
        .navigationDestination(item: pushedCountdown) { route in
            CountdownDetailView(event: route.event, isFromPeople: route.isFromPeople)
        }
    }

    /// Every countdown is a card that opens its detail: a plan opens the plan,
    /// a countdown or a People birthday opens CountdownDetailView. The push is
    /// driven by state on the List (`pushedTrip` / `pushedCountdown`), NOT a
    /// NavigationLink inside the row: a row-owned push pops the moment its row
    /// moves section or disappears — which changing the date, the time, or
    /// planning something around a countdown all do.
    @ViewBuilder
    private func card(_ item: Countdown, large: Bool) -> some View {
        // One plain Button + contextMenu (+ List-native swipe): the family's
        // measured-safe pairing. Menus only for admins — an EMPTY contextMenu
        // still installs the interaction.
        let tappable = Button { open(item) } label: { CountdownCard(item: item, large: large) }
            .buttonStyle(.plain)
            .cardRow()
        switch item.source {
        case .countdown(let e) where canEdit:
            tappable
                .contextMenu {
                    Button("Edit countdown", systemImage: "pencil") { editing = e }
                    Button("Plan something around it…", systemImage: "calendar.badge.plus") { planFrom = e }
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = e }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { deleting = e } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
        case .birthday(let e) where canEdit:
            tappable
                .contextMenu {
                    Button("Plan something around it…", systemImage: "calendar.badge.plus") { planFrom = e }
                }
        default:
            tappable
        }
    }

    private func open(_ item: Countdown) {
        switch item.source {
        case .plan(let trip):   pushedTrip.wrappedValue = trip
        case .countdown(let e): pushedCountdown.wrappedValue = .countdown(e)
        case .birthday(let e):  pushedCountdown.wrappedValue = .birthday(e)
        }
    }

    /// One-off countdowns whose day has gone by, newest first. (Annual ones
    /// never go past — they roll to next year.) Hidden under a header you tap,
    /// the way the Plans board keeps "Not going".
    private var pastCountdowns: [FamilyEvent] {
        guard filter == .all || filter == .countdowns else { return [] }
        return events.memories.filter { e in
            guard e.tripID == nil else { return false }
            if e.eventType == FamilyEventType.birthday.rawValue && !showBirthdays { return false }
            if e.eventType == FamilyEventType.holiday.rawValue && !showHolidays { return false }
            let s = search.trimmingCharacters(in: .whitespaces)
            return s.isEmpty || e.title.localizedCaseInsensitiveContains(s)
        }
    }

    private var pastSection: some View {
        Section {
            if showPast || !search.isEmpty {
                ForEach(pastCountdowns) { e in
                    Button { pushedCountdown.wrappedValue = .countdown(e) } label: {
                        HStack(spacing: 12) {
                            // Her own emoji, when she typed one; else the hourglass line icon.
                            if let emoji = e.emoji?.nilIfBlank {
                                Text(emoji).font(.title3)
                            } else {
                                Image(systemName: "hourglass").font(.title3)
                                    .foregroundStyle(DataKind.countdown.color)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.title).foregroundStyle(FamilyPalette.ink)
                                Text(CountdownFormat.date(e.eventDate))
                                    .font(.caption).foregroundStyle(FamilyPalette.inkSecondary)
                            }
                            Spacer()
                            Text("\(-e.daysAway)d ago")
                                .font(.caption).foregroundStyle(FamilyPalette.inkSecondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Button {
                withAnimation { showPast.toggle() }
            } label: {
                HStack {
                    Text("Past (\(pastCountdowns.count))")
                    Spacer()
                    Image(systemName: showPast ? "chevron.down" : "chevron.right").font(.caption)
                }
            }
            .foregroundStyle(FamilyPalette.inkSecondary)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(filter == .all ? "Nothing to count down to" : "No \(filter.rawValue.lowercased())",
                  systemImage: "hourglass")
        } description: {
            Text(filter == .all
                 ? "Add a countdown for an anniversary, a holiday, or anything you're looking forward to — or plan a trip or an event."
                 : "Nothing coming up here. Try another filter above.")
        } actions: {
            if filter != .trips && filter != .events && canEdit {
                Button("New Countdown") { isCreatingCountdown = true }
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Pieces shared with Home

/// A countdown row: icon, title, date and detail, and the number of days.
struct CountdownRow: View {
    let item: Countdown
    var showsChevron = false

    var body: some View {
        HStack(spacing: 12) {
            CountdownIcon(item: item, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(FamilyPalette.ink)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(FamilyPalette.inkSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            CountdownNumber(item: item)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(FamilyPalette.inkTertiary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        CountdownFormat.subtitle(item)
    }
}

struct CountdownIcon: View {
    let item: Countdown
    var size: CGFloat = 38
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    private var s: CGFloat { size * min(scale, 1.4) }

    var body: some View {
        ZStack {
            Circle().fill(item.tint.opacity(0.15))
            if let emoji = item.emoji {
                Text(emoji).font(.system(size: s * 0.5))
            } else {
                Image(systemName: item.systemImage)
                    .font(.system(size: s * 0.42, weight: .semibold))
                    .foregroundStyle(item.tint)
            }
        }
        .frame(width: s, height: s)
        .accessibilityHidden(true)
    }
}

/// The trailing number: "12 days", "Today", or "Now · 3d left".
struct CountdownNumber: View {
    let item: Countdown

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(CountdownFormat.value(item))
                .font(.system(.title2, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(isSoon ? item.tint : FamilyPalette.ink)
            if let unit = CountdownFormat.shortUnit(item) {
                Text(unit).font(.caption).foregroundStyle(FamilyPalette.inkSecondary)
            }
        }
    }

    private var isSoon: Bool { item.isHappeningNow || item.daysAway <= 7 }
}

enum CountdownFormat {
    /// The shared wording for this item (Shared/CountdownWording).
    static func wording(_ item: Countdown) -> CountdownWording.Result {
        CountdownWording.describe(daysAway: item.daysAway, daysLeft: item.daysUntilEnd)
    }

    /// The big figure: "69", "Today", "Day 2".
    static func value(_ item: Countdown) -> String { wording(item).number }

    /// The small line under it: "days", "of 3", nil for a bare word.
    static func shortUnit(_ item: Countdown) -> String? {
        let w = wording(item)
        return [w.prefix, w.unit].compactMap { $0 }.joined(separator: " ").nilIfBlank
    }

    /// The whole phrase ("in 69 days", "Day 2 of 3").
    static func phrase(_ item: Countdown) -> String { wording(item).text }

    /// "Sat, Sep 27 · 7:30 PM · Turns 34" — the time only when one is set.
    static func subtitle(_ item: Countdown) -> String {
        [date(item.date), TimeOfDay.label(item.time), item.detail].compactMap { $0 }.joined(separator: " · ")
    }

    /// "Sat, Sep 27" — with the year once it isn't this year.
    static func date(_ d: Date) -> String {
        let sameYear = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
        return sameYear
            ? d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            : d.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

private extension View {
    /// A card sitting in a List row: full row width, no cell fill, no separator.
    func cardRow() -> some View {
        self
            .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}
