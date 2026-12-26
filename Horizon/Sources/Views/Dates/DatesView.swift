import SwiftUI
import AppShellKit

/// The Dates tab: date-night ideas → scheduled outings → rated memories.
/// Stops map to the shared `fam_places` library.
struct DatesView: View {
    @Environment(DateNightsStore.self) private var dates
    @Environment(DateMoviesStore.self) private var movies
    @Environment(FamilyStore.self) private var family
    @Environment(\.scenePhase) private var scenePhase

    @State private var editing: DateNight?
    @State private var creating = false
    @State private var deleteFailed = false
    /// The date waiting on "Delete?" (context menu; the editor has its own).
    @State private var deleting: DateNight?

    // Bare root — AppShell owns this tab's NavigationStack.
    var body: some View {
        // Loading, failed and empty are three screens; unknown is never empty.
        LoadStateView(state: loadState, retry: { Task { await dates.load() } }, empty: { emptyState }) {
            if loadState == .loading {
                ScrollView { SkeletonCards() }.scrollDisabled(true)
            } else {
                list
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(FamilyPalette.groundGrouped.ignoresSafeArea())
            .navigationTitle("Dates")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { creating = true } label: { Label("New date", systemImage: "plus") }
                }
            }
            // Every appear and every return to the foreground, not only when empty: a
            // date planned in Popcorn otherwise never showed without a pull-to-refresh.
            // `load()` is single-flight and keeps the shown rows on a failure.
            .task { await dates.load() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await dates.load() }
            }
            .task(id: linkedMovieIDs) { await movies.resolve(ids: linkedMovieIDs) }
            .alert("Couldn't delete", isPresented: $deleteFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(dates.error ?? "")
            }
            // Above the shell, so a fold keeps the editor and its draft (P-11).
            .foldSafeSheet(item: $editing, aboveShell: true) { DateNightEditView(existing: $0) }
            .foldSafeSheet(isPresented: $creating, aboveShell: true) { DateNightEditView(existing: nil) }
            .confirmDelete(item: $deleting,
                           title: { "Delete \"\($0.title)\"?" },
                           message: { _ in "This date is removed for everyone in the family." },
                           action: { d in Task { if await !dates.delete(d) { deleteFailed = true } } })
    }

    private var loadState: LoadState {
        #if DEBUG
        if let forced = DemoMode.forcedLoadState { return forced }
        #endif
        if !dates.hasLoaded { return dates.loadError.map { .failed($0) } ?? .loading }
        return dates.dates.isEmpty ? .empty : .loaded
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if !dates.upcoming.isEmpty {
                    sectionHeader("Upcoming", systemImage: "heart")
                    if let hero = dates.upcoming.first {
                        card(hero) { HeroDateCard(date: hero, movie: movies.movie(hero.movieID)) }
                    }
                    ForEach(Array(dates.upcoming.dropFirst())) { d in
                        card(d) { DateCard(date: d, movie: movies.movie(d.movieID)) }
                    }
                }
                if !dates.ideas.isEmpty {
                    sectionHeader("Ideas", systemImage: "lightbulb")
                        .padding(.top, 6)
                    ForEach(dates.ideas) { d in card(d) { DateCard(date: d, movie: movies.movie(d.movieID)) } }
                }
                if !dates.past.isEmpty {
                    sectionHeader("Memories", systemImage: "sparkles")
                        .padding(.top, 6)
                    ForEach(dates.past) { d in card(d) { DateCard(date: d, movie: movies.movie(d.movieID)) } }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
        .refreshable {
            await dates.load()
            await movies.resolve(ids: linkedMovieIDs, force: true)
        }
    }

    private var linkedMovieIDs: [UUID] { dates.dates.compactMap(\.movieID) }

    private func card<Content: View>(_ d: DateNight, @ViewBuilder _ content: () -> Content) -> some View {
        Button { editing = d } label: { content() }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Edit", systemImage: "pencil") { editing = d }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = d }
            }
    }

    private func sectionHeader(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).foregroundStyle(DataKind.date.color)
                .accessibilityHidden(true)
            Text(title).font(.title3.bold())
            Spacer()
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No dates yet", systemImage: "heart.text.square")
        } description: {
            Text("Save ideas for dates, then schedule them when you're ready.")
        } actions: {
            Button { creating = true } label: {
                Text("Add a date idea").fontWeight(.semibold)
            }
            .buttonStyle(HorizonPrimaryButtonStyle())
        }
    }
}

// MARK: - Category styling

/// Icon per date "vibe"; every date wears the one date colour (colour means data, not vibe).
private func dateCategoryStyle(_ category: String?) -> (icon: String, color: Color) {
    let color = DataKind.date.color
    switch DateNightCategory(rawValue: category ?? "") {
    case .dinner:    return ("fork.knife", color)
    case .activity:  return ("figure.walk", color)
    case .stayIn:    return ("sofa", color)
    case .adventure: return ("mountain.2", color)
    case .none:      return ("heart", color)
    }
}

/// The shared countdown wording for a date still ahead ("Today", "in 12 days"), else nil.
private func dateCountdownText(_ when: Date?) -> String? {
    guard let when else { return nil }
    let cal = Calendar.current
    let today = CountdownWording.ordinal(of: Date(), calendar: cal)
    let day = CountdownWording.ordinal(of: when, calendar: cal)
    guard day >= today else { return nil }
    return CountdownWording.describe(today: today, start: day).text
}

/// Featured card for the next upcoming date: the card surface, the category and the shared
/// countdown wording as chips, the title large. No fixed height, so Dynamic Type can grow it.
private struct HeroDateCard: View {
    let date: DateNight
    let movie: DateMovie?
    private var style: (icon: String, color: Color) { dateCategoryStyle(date.category) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                KindChip(.date, date.category ?? "Date", symbol: style.icon)
                Spacer(minLength: 8)
                if let cd = dateCountdownText(date.scheduledAt) {
                    KindChip(.date, cd)
                }
            }
            HStack(alignment: .bottom, spacing: 12) {
                if let movie {
                    MoviePoster(urlString: movie.posterURL, width: 56)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(date.title).font(.title2.bold()).foregroundStyle(FamilyPalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if let title = movie?.title(besides: date.title) {
                        Label(title, systemImage: "film")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(FamilyPalette.ink)
                    }
                    if date.primaryLocationName != nil || date.scheduledAt != nil {
                        FlowLayout(spacing: 12) {
                            if let loc = date.primaryLocationName {
                                Label(loc, systemImage: "mappin.and.ellipse")
                            }
                            if let when = date.scheduledAt {
                                Label(when.formatted(.dateTime.weekday(.abbreviated).hour().minute()),
                                      systemImage: "clock")
                            }
                        }
                        .font(.caption).foregroundStyle(FamilyPalette.inkSecondary)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
        .accessibilityElement(children: .combine)
    }
}

/// Standard elevated card for upcoming (beyond the hero), ideas, and memories.
private struct DateCard: View {
    let date: DateNight
    let movie: DateMovie?
    private var style: (icon: String, color: Color) { dateCategoryStyle(date.category) }

    var body: some View {
        HStack(spacing: 12) {
            if let movie {
                MoviePoster(urlString: movie.posterURL, width: 46)
            } else {
                KindIconTile(.date, symbol: style.icon, size: 46)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(date.title).font(.headline).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let title = movie?.title(besides: date.title) {
                    Label(title, systemImage: "film")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                FlowLayout(spacing: 6) {
                    if let cat = date.category {
                        KindChip(.date, cat)
                    }
                    if let loc = date.primaryLocationName {
                        Label(loc, systemImage: "mappin.and.ellipse")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let dests = date.destinations, dests.count > 1 {
                        Text("\(dests.count) stops").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }

            Spacer(minLength: 8)
            trailing.fixedSize()
        }
        .padding(12)
        .horizonCard()
    }

    @ViewBuilder private var trailing: some View {
        if date.isPast, let rating = date.rating {
            HStack(spacing: 1) {
                ForEach(1..<6) { i in
                    Image(systemName: i <= rating ? "star.fill" : "star").font(.caption2)
                }
            }
            .foregroundStyle(DataKind.date.color)
        } else if let when = date.scheduledAt {
            VStack(alignment: .trailing, spacing: 2) {
                Text(when.formatted(.dateTime.month(.abbreviated).day()))
                    .font(.caption.weight(.semibold))
                Text(when.formatted(.dateTime.hour().minute()))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        } else if date.ideaOnly {
            Image(systemName: "calendar.badge.plus")
                .font(.body).foregroundStyle(style.color)
        }
    }
}

// MARK: - Edit / Create Sheet

struct DateNightEditView: View {
    let existing: DateNight?

    @Environment(DateNightsStore.self) private var dates
    @Environment(DateMoviesStore.self) private var movies
    @Environment(FamilyStore.self) private var family
    @Environment(TripsStore.self) private var trips
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var category = DateNightCategory.dinner.rawValue
    @State private var destinations: [DateNightDestination] = []
    @State private var estCost = ""
    @State private var notes = ""
    @State private var hasSchedule = false
    @State private var scheduledAt = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
    @State private var rating: Int = 0
    @State private var reviewNotes = ""
    @State private var isSaving = false

    @State private var seeded = false
    @State private var movieID: UUID?
    @State private var pickingMovie = false
    @State private var deleteFailed = false
    @State private var confirmingDelete: DateNight?

    // Location search sheet
    @State private var addingLocation = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Date idea") {
                    TextField("e.g. Sushi at Mikuni", text: $title)
                    Picker("Vibe", selection: $category) {
                        ForEach(DateNightCategory.allCases, id: \.self) { c in
                            Text(c.rawValue).tag(c.rawValue)
                        }
                    }
                }

                Section("Movie") {
                    Button { pickingMovie = true } label: { movieRow }
                        .buttonStyle(.plain)
                    if movieID != nil {
                        Button("Remove movie", role: .destructive) { movieID = nil }
                    }
                }

                // MARK: Destinations / stops
                Section {
                    ForEach(destinations.indices, id: \.self) { idx in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(destinations[idx].name).font(.subheadline)
                                if let addr = destinations[idx].address, !addr.isEmpty {
                                    Text(addr)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let mapsURL = destinations[idx].mapsURL,
                               let url = URL(string: mapsURL) {
                                Link(destination: url) {
                                    Image(systemName: "map.fill")
                                        .foregroundStyle(.blue)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Open in Maps")
                            }
                            // Inline remove — swipeActions are blocked by editMode
                            Button {
                                destinations.remove(at: idx)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove destination")
                        }
                    }
                    .onMove { from, to in destinations.move(fromOffsets: from, toOffset: to) }

                    Button {
                        addingLocation = true
                    } label: {
                        Label("Add Stop", systemImage: "plus.circle")
                    }
                } header: {
                    Text("Stops / Locations")
                } footer: {
                    if destinations.isEmpty {
                        Text("Search for a restaurant, venue, or area.")
                    }
                }

                Section("Cost / Notes") {
                    TextField("Estimated cost (optional)", text: $estCost).keyboardType(.decimalPad)
                    TextField("Notes", text: $notes, axis: .vertical).lineLimit(2...5)
                }
                Section("Schedule") {
                    Toggle("Schedule this date", isOn: $hasSchedule)
                    if hasSchedule {
                        DatePicker("When", selection: $scheduledAt)
                    }
                }
                if hasSchedule && scheduledAt < Date() {
                    Section("Review") {
                        Stepper(value: $rating, in: 0...5) {
                            HStack {
                                Text("Rating")
                                Spacer()
                                HStack(spacing: 1) {
                                    ForEach(1..<6) { i in
                                        Image(systemName: i <= rating ? "star.fill" : "star")
                                    }
                                }
                                .foregroundStyle(.orange)
                            }
                        }
                        TextField("How was it?", text: $reviewNotes, axis: .vertical)
                            .lineLimit(2...5)
                    }
                }
                if existing != nil {
                    Section {
                        Button("Delete", role: .destructive) { confirmingDelete = existing }
                    }
                }
            }
            .sheet(isPresented: $pickingMovie) { DateMoviePicker(selection: $movieID) }
            .confirmDelete(item: $confirmingDelete,
                           title: { "Delete \"\($0.title)\"?" },
                           message: { _ in "This date is removed for everyone in the family." },
                           action: { d in
                               Task { if await dates.delete(d) { dismiss() } else { deleteFailed = true } }
                           })
            .alert("Couldn't delete", isPresented: $deleteFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(dates.error ?? "")
            }
            .navigationTitle(existing == nil ? "New Date" : "Edit Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving { ProgressView() } else { Text("Save") }
                    }
                    .disabled(isSaving || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .environment(\.editMode, .constant(.active))
        }
        .onAppear {
            guard !seeded else { return }
            seeded = true
            if let e = existing {
                title    = e.title
                category = e.category ?? DateNightCategory.dinner.rawValue
                if let dests = e.destinations, !dests.isEmpty {
                    destinations = dests
                }
                estCost = e.estCost.map { String($0) } ?? ""
                notes = e.notes ?? ""
                if let s = e.scheduledAt { hasSchedule = true; scheduledAt = s }
                rating = e.rating ?? 0
                reviewNotes = e.reviewNotes ?? ""
                movieID = e.movieID
            }
        }
        .task {
            if let id = existing?.movieID { await movies.resolve(ids: [id]) }
        }
        .sheet(isPresented: $addingLocation) {
            LocationSearchSheet { result in
                destinations.append(DateNightDestination(
                    name: result.name,
                    address: result.address.isEmpty ? nil : result.address,
                    mapsURL: result.mapsURL
                ))
                // Auto-save to the shared family Places library so it shows up
                // in the location pickers and can be reused across dates/trips.
                if let familyID = family.familyID {
                    Task {
                        await trips.saveIfNew(
                            familyID: familyID,
                            name: result.name,
                            address: result.address,
                            mapsURL: result.mapsURL
                        )
                    }
                }
            }
        }
    }

    private var movieRow: some View {
        HStack(spacing: 10) {
            if let movie = movies.movie(movieID) {
                MoviePoster(urlString: movie.posterURL, width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(movie.title).font(.subheadline)
                    if let year = movie.year {
                        Text(String(year)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Label(movieID == nil ? "Choose a movie" : "Linked movie", systemImage: "film")
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    private func save() async {
        guard let familyID = family.familyID else { return }
        isSaving = true
        let d = DateNight(
            id: existing?.id ?? UUID(),
            familyID: familyID,
            title: title.trimmingCharacters(in: .whitespaces),
            category: category,
            destinations: destinations.isEmpty ? nil : destinations,
            estCost: Double(estCost),
            notes: notes.isEmpty ? nil : notes,
            ideaOnly: !hasSchedule,
            scheduledAt: hasSchedule ? scheduledAt : nil,
            rating: rating == 0 ? nil : rating,
            reviewNotes: reviewNotes.isEmpty ? nil : reviewNotes,
            photoURL: existing?.photoURL,
            movieID: movieID,
            createdBy: existing?.createdBy ?? family.currentMember?.userID,
            createdAt: existing?.createdAt ?? Date(),
            updatedAt: Date()
        )
        let ok = await dates.save(d, movieChanged: movieID != existing?.movieID)
        isSaving = false
        if ok { dismiss() }
    }
}
