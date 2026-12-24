import SwiftUI
import PhotosUI
import AppShellKit

struct TripDetailView: View {
    let trip: Trip
    @Environment(TripsStore.self) private var trips
    @Environment(FamilyStore.self) private var family
    @Environment(TravelerProfilesStore.self) private var travelerProfiles
    @Environment(EventsStore.self) private var events
    @Environment(TripModeStore.self) private var tripMode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Absent when hosted outside `MainTabView` (RootView's deep-link sheet).
    @Environment(ShellContinuity.self) private var continuity: ShellContinuity?
    /// True only where this view survives a fold (Plans' list push and detail
    /// column): the editor then opens above the shell and keeps its draft. In a
    /// sheet it must stay a local sheet, since a root sheet can't present over one.
    private let editsAboveShell: Bool

    @State private var detail: TripDetailStore
    @State private var showEdit = false
    @State private var confirmDelete = false
    @State private var editingReservation: Reservation?
    /// A pasted booking waiting for the paste sheet to finish closing, then
    /// opened in the editor from that sheet's `onDismiss` (no timed wait).
    @State private var pendingReview: Reservation?
    @State private var editingActivity: ItineraryEditContext?
    @State private var coverItem: PhotosPickerItem?
    @State private var showMemories = false
    @State private var showMoodBoard = false
    @State private var coverError: String?
    @State private var calendarMessage: String?
    @State private var calendarIsError = false
    @State private var showPasteReservation = false
    @State private var showCoverCrop = false
    @State private var showCapture = false
    @State private var bannerAspect: CGFloat?
    @State private var editingStartTime = false

    init(trip: Trip, editsAboveShell: Bool = false) {
        self.trip = trip
        self.editsAboveShell = editsAboveShell
        _detail = State(initialValue: TripDetailStore(tripID: trip.id))
    }

    private func openEditor() {
        if editsAboveShell, let continuity {
            continuity.present(.editTrip(current), tripID: current.id)
        } else {
            showEdit = true
        }
    }

    /// Always render the freshest copy from the store (after an edit).
    private var current: Trip { trips.trips.first { $0.id == trip.id } ?? trip }

    /// On an iPhone Duo held half-open like a laptop (tabletop), the fold is a
    /// horizontal division band across this view: the itinerary goes on the upper
    /// half and the map and places on the lower half, the same controls as the
    /// scrolling layout. The decision comes only from the system's reserved
    /// division region (never the hinge angle, idiom or orientation); flat, closed
    /// or anywhere else this is the ordinary scrolling page (horizon#9).
    @ViewBuilder private var foldAwareContent: some View {
        #if targetEnvironment(macCatalyst)
        standardLayout
        #else
        if #available(iOS 27.1, *) {
            GeometryReader { proxy in
                let bands = proxy.reservedRegions(kind: .division)
                    .filter(\.isActive).map(\.frame)
                if let fold = TabletopFold(bands: bands, in: proxy.size) {
                    tabletopLayout(fold)
                } else {
                    standardLayout
                }
            }
        } else {
            standardLayout
        }
        #endif
    }

    /// Every section of the scrolling page stays reachable: the plan (itinerary,
    /// then bookings) above the fold, and below it the map and places first, then
    /// everything else in the usual order, scrolling.
    private func tabletopLayout(_ fold: TabletopFold) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 20) {
                    itinerarySection
                    reservationsSection
                }
                .padding()
            }
            .frame(height: fold.upperHeight)
            Color.clear.frame(height: fold.bandHeight)
            ScrollView {
                VStack(spacing: 20) {
                    mapAndPlaces
                    coverBanner
                    header
                    aboutSection(includesMapAndPlaces: false)
                    detailsSection
                }
                .padding()
            }
            .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder private var mapAndPlaces: some View {
        if !mapEntries.isEmpty { TripMapView(entries: mapEntries) }
        TripPlacesSection(store: detail, familyID: current.familyID, isTravel: current.kind.isTravel)
    }

    /// Band A: who, where, weather.
    private func aboutSection(includesMapAndPlaces: Bool) -> some View {
        VStack(spacing: 20) {
            // Trips keep the quick traveler avatars; parties/gatherings get a
            // full RSVP guest list (invited → going/maybe/declined).
            if current.kind.isTravel {
                travelersStrip
            } else {
                AttendeesSection(tripID: current.id, familyID: current.familyID,
                                 peopleLabel: current.kind.peopleLabel,
                                 travelerNames: current.travelers ?? [])
            }
            if !passportWarnings.isEmpty { passportCallout }
            overview
            TripModeCard(trip: current)
            TripSetupSection(trip: current)
            if includesMapAndPlaces { mapAndPlaces }
            TripWeatherSection(
                trip: current,
                destinationName: trips.destination(for: current)?.name ?? current.destination,
                place: weatherPlace)
            if current.isSomeday { somedayCallout }
        }
    }

    /// Band C: notes, todos, packing, money, documents, links.
    private var detailsSection: some View {
        VStack(spacing: 20) {
            notesSection
            TripTodosSection(store: detail, familyID: current.familyID, kind: current.kind)
            // Packing + travel Documents are trip-only — a party/gathering doesn't
            // pack a suitcase or need passports/boarding passes.
            if current.kind.isTravel {
                TripPackingSection(store: detail, trip: current)
            }
            TripMoneySection(store: detail, trip: current, familyID: current.familyID)
            if current.kind.isTravel {
                TripDocumentsSection(store: detail, familyID: current.familyID)
            }
            TripLinksSection(store: detail, kind: current.kind)
        }
    }

    private var standardLayout: some View {
        ScrollView {
            VStack(spacing: 20) {
                coverBanner
                header
                // Three bands, in the order the trip has always read. On regular
                // width with room for two phone-width columns, the plan (bookings
                // + itinerary) gets its own column beside everything that
                // describes the trip; anywhere narrower they stack A, B, C exactly
                // as before. One set of views either way, so rotating or resizing
                // never resets a section's state.
                TripColumnsLayout(allowsColumns: horizontalSizeClass == .regular) {
                    aboutSection(includesMapAndPlaces: true)
                    VStack(spacing: 20) {
                        reservationsSection
                        itinerarySection
                    }
                    detailsSection
                }
            }
            .padding()
            // Readable width: one column is capped at 672 so the trip reads like a
            // document, not a phone screen pulled wide. Two columns get a wider cap,
            // still short of edge-to-edge on a 13" landscape iPad.
            .frame(maxWidth: horizontalSizeClass == .regular ? TripColumnsLayout.wideMax
                                                             : TripColumnsLayout.stackedMax)
            .frame(maxWidth: .infinity)
        }
    }

    var body: some View {
        foldAwareContent
        .navigationTitle(current.name)
        #if !targetEnvironment(macCatalyst)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showCapture = true
                } label: {
                    Label("Quick add from text", systemImage: "sparkles")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Edit \(current.kind.label.lowercased())", systemImage: "pencil") { openEditor() }
                    if let url = DeepLinkRouter.link(forTrip: current.id) {
                        ShareLink(item: url, subject: Text(current.name),
                                  message: Text("Open “\(current.name)” in Horizon")) {
                            Label("Share link", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button("Duplicate \(current.kind.label.lowercased())", systemImage: "plus.square.on.square") {
                        Task { await duplicate() }
                    }
                    Button("Mood Board", systemImage: "square.grid.2x2") { showMoodBoard = true }
                    Button("Memories", systemImage: "photo.on.rectangle.angled") { showMemories = true }
                    if current.coverPhotoURL?.nilIfBlank != nil {
                        Button("Adjust cover crop", systemImage: "crop") { showCoverCrop = true }
                        Button("Remove cover photo", systemImage: "photo") {
                            Task { await trips.clearTripCover(tripID: current.id) }
                        }
                    }
                    if current.archived {
                        Button("Restore trip", systemImage: "arrow.uturn.backward") {
                            Task { await restore() }
                        }
                    } else {
                        Button("Mark as not going", systemImage: "xmark.bin") {
                            Task { await archive() }
                        }
                    }
                    Button("Delete \(current.kind.label.lowercased())", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
        }
        .task { await detail.load() }
        .task { await tripMode.refreshIfStale() }
        // An editor shown above the shell may have saved through the store of the
        // screen a fold replaced; reload so this one shows it.
        // Only an editor this plan opened: another screen's editor closing is not ours.
        .onChange(of: continuity?.editorDismissals) { _, _ in
            guard editsAboveShell, continuity?.lastDismissedTripID == trip.id else { return }
            Task { await detail.load(joining: false) }
        }
        // Sections and pushed lists (packing, purchases, documents) follow suit.
        .environment(\.opensSheetsAboveShell, editsAboveShell)
        // Who may write expenses/splits (horizon#7) — the store needs it for saves.
        .onChange(of: family.currentMember, initial: true) { _, member in
            detail.currentMember = member
        }
        .task {
            await family.refreshIfStale()
            await travelerProfiles.refreshIfStale()
        }
        .sheet(isPresented: $showEdit) { TripEditView(trip: current) }
        // Pushed from a tab root, every editor below opens above the shell, so a
        // fold keeps it and its draft (horizon#9); in a sheet they stay local.
        .foldSafeSheet(isPresented: $showCapture, aboveShell: editsAboveShell) {
            QuickCaptureView(store: detail, trip: current, familyID: current.familyID)
        }
        .foldSafeSheet(item: $editingReservation, aboveShell: editsAboveShell) { res in
            ReservationEditView(reservation: res).environment(detail)
        }
        .foldSafeSheet(item: $editingActivity, aboveShell: editsAboveShell) { ctx in
            ItineraryActivityEditView(store: detail, activity: ctx.activity,
                                      fromDayID: ctx.fromDayID, initialDate: ctx.date)
                .environment(detail)
        }
        .foldSafeSheet(isPresented: $showMemories, aboveShell: editsAboveShell) {
            MemoriesView(store: detail, tripName: current.name)
        }
        .foldSafeSheet(isPresented: $showMoodBoard, aboveShell: editsAboveShell) {
            TripMoodBoardView(tripID: current.id, familyID: current.familyID, tripName: current.name)
        }
        .foldSafeSheet(isPresented: $showCoverCrop, aboveShell: editsAboveShell) {
            let id = current.id
            CoverCropView(cover: current.coverPhotoURL,
                          focus: UnitPoint(x: current.coverFocusX, y: current.coverFocusY),
                          bannerAspect: bannerAspect) { f in
                await trips.saveCoverFocus(tripID: id, x: f.x, y: f.y)
            }
        }
        .foldSafeSheet(isPresented: $editingStartTime, aboveShell: editsAboveShell) {
            TimeOfDaySheet(title: "Start time", current: current.startTime) { t in
                let plan = current
                guard await trips.saveStartTime(tripID: plan.id, time: t) else {
                    ActionErrors.shared.report("Couldn't save the start time. \(trips.errorMessage ?? "")")
                    return false
                }
                // Keep the hidden calendar copy's time in step.
                await events.syncCountdown(forTripID: plan.id, familyID: plan.familyID,
                                           name: plan.name, departDate: plan.departDate,
                                           startTime: t, createdBy: family.currentMember?.userID)
                return true
            }
        }
        .foldSafeSheet(isPresented: $showPasteReservation, aboveShell: editsAboveShell,
                       onDismiss: openPendingReview) {
            PasteReservationSheet(familyID: current.familyID, tripID: current.id,
                                  tripStart: current.departDate, tripEnd: current.returnDate, onReview: { parsed in
                // Opened once the paste sheet has finished closing (`openPendingReview`).
                pendingReview = parsed
            }, onImportMany: { list in
                var failed: [Reservation] = []
                for r in list where await !detail.saveReservation(r) { failed.append(r) }
                return failed
            })
        }
        .confirmationDialog("Delete this \(current.kind.label.lowercased())?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(current.kind.label)", role: .destructive) {
                Task {
                    // The database drops the countdown copy with the trip (trigger
                    // fam_trips_drop_plan_copy); a refused delete leaves both.
                    let plan = current
                    guard await trips.delete(plan) else { return }
                    events.forgetDeletedTrip(plan.id)
                    dismiss()
                }
            }
        }
        .alert(calendarIsError ? "Couldn't add to Calendar" : "Added to Calendar",
               item: $calendarMessage) { _ in
            Button("OK", role: .cancel) { calendarMessage = nil }
        } message: { message in Text(message) }
        // Every foldSafeSheet above and in the sections: closing one reloads only this plan.
        .environment(\.sheetOwnerTripID, trip.id)
    }

    private func openPendingReview() {
        guard let parsed = pendingReview else { return }
        pendingReview = nil
        editingReservation = parsed
    }

    /// "Not going": archive the trip and drop its countdown.
    private func archive() async {
        // Archive first: a refused archive must not cost the plan its countdown.
        guard await trips.setArchived(current, true) else { return }
        await events.deleteForTrip(current.id, keepingLinks: true)
        dismiss()
    }

    private func restore() async {
        guard await trips.setArchived(current, false) else { return }
        // Rebuild the countdown for a dated trip.
        await events.syncCountdown(forTripID: current.id, familyID: current.familyID,
                                   name: current.name, departDate: current.departDate,
startTime: current.startTime,
                                   createdBy: family.currentMember?.userID)
    }

    private func addToCalendar(_ res: Reservation) async {
        do {
            try await CalendarService.add(reservation: res, tripName: current.name)
            calendarIsError = false
            calendarMessage = "\(res.title.isEmpty ? res.type.label : res.title) was added to your calendar."
        } catch {
            calendarIsError = true
            calendarMessage = error.localizedDescription
        }
    }

    // MARK: Passport expiry warnings

    /// Travelers on this trip whose passport is expired or within 6 months of
    /// the departure date.
    private var passportWarnings: [(name: String, warning: PassportWarning)] {
        guard current.departDate != nil || !current.isSomeday else { return [] }
        let names = current.travelers ?? []
        return names.compactMap { name in
            guard let member = family.members.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
                  let profile = travelerProfiles.profile(for: member.id),
                  let warning = profile.passportValidityWarning(forDeparture: current.departDate)
            else { return nil }
            return (name, warning)
        }
    }

    private var passportCallout: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Passport check", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.bold())
                .foregroundStyle(.orange)
            ForEach(passportWarnings, id: \.name) { w in
                Text(w.warning == .expired
                     ? "\(w.name)'s passport is expired."
                     : "\(w.name)'s passport expires within 6 months of departure — some countries require 6 months' validity.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Header + overview

    // With a cover set, the photo itself is NOT a picker: Reframe and Change are
    // two separate pills with nothing layered under either. Reframe used to float
    // over a full-banner PhotosPicker, and taps on it fell through to the picker —
    // "Reframe opens the photo picker" (her report, 2026-09-13). Before there's a
    // cover, the whole banner stays one big "Add cover photo" target.
    private var coverBanner: some View {
        let hasCover = current.coverPhotoURL?.nilIfBlank != nil
        return Group {
            if hasCover {
                AdjustableCoverImage(cover: current.coverPhotoURL,
                                     focus: UnitPoint(x: current.coverFocusX, y: current.coverFocusY)) {
                    Color.secondary.opacity(0.12)
                }
                .frame(height: 170)
                .frame(maxWidth: .infinity)
                // Adjust Cover previews at exactly this shape (see CoverCropView).
                .onGeometryChange(for: CGFloat.self) { $0.size.width / max($0.size.height, 1) } action: {
                    bannerAspect = $0
                }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(alignment: .bottom) {
                    HStack {
                        Button { showCoverCrop = true } label: {
                            Label("Reframe", systemImage: "crop")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .glassSurface(in: Capsule(), fallback: .ultraThinMaterial)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        PhotosPicker(selection: $coverItem, matching: .images) {
                            Label("Change", systemImage: "camera.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .glassSurface(in: Capsule(), fallback: .ultraThinMaterial)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                }
            } else {
                PhotosPicker(selection: $coverItem, matching: .images) {
                    ZStack {
                        LinearGradient(colors: [Theme.Colors.brand.opacity(0.35), Theme.Colors.brand.opacity(0.15)],
                                       startPoint: .top, endPoint: .bottom)
                        Label("Add cover photo", systemImage: "photo.badge.plus").foregroundStyle(.white)
                    }
                    .frame(height: 170)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            }
        }
        .onChange(of: coverItem) { _, item in
            guard let item else { return }
            Task {
                guard let jpeg = await item.loadUploadJPEG() else {
                    coverError = "Couldn't read that photo. If it's stored in iCloud, open it in Photos once, then try again."
                    coverItem = nil; return
                }
                let ok = await trips.setTripCover(tripID: current.id, familyID: current.familyID, imageData: jpeg)
                if !ok { coverError = trips.errorMessage ?? "Upload failed. Check your connection." }
                coverItem = nil
            }
        }
        .alert("Couldn't add cover", item: $coverError) { _ in
            Button("OK", role: .cancel) { coverError = nil }
        } message: { message in Text(message) }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Text(current.countdownText)
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .foregroundStyle(current.isSomeday ? .purple : Theme.Colors.brand)
            Text(TripFormat.dateRange(current.departDate, current.returnDate))
                .font(.headline).foregroundStyle(.secondary)
            if let length = current.lengthLabel {
                Text(length)
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            // A live clock to the second while the plan is still ahead, and the
            // start time that makes it exact.
            if let start = current.startMoment, !current.isPast,
               (current.daysUntilDeparture ?? -1) >= 0 {
                LiveCountdown(target: start, hasExactTime: current.startTime != nil)
                    .padding(.top, 6)
                Button {
                    editingStartTime = true
                } label: {
                    Label(TimeOfDay.label(current.startTime).map { "Starts at \($0)" } ?? "Add a start time",
                          systemImage: "clock")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var travelersStrip: some View {
        if let travelers = current.travelers, !travelers.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(travelers, id: \.self) { name in
                        VStack(spacing: 4) {
                            PersonAvatar(name: name, avatarURL: family.members.first { $0.name == name }?.avatarURL, size: 44)
                            Text(name.split(separator: " ").first.map(String.init) ?? name)
                                .font(.caption).lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private var overview: some View {
        VStack(spacing: 0) {
            if let dest = destinationName { row(current.kind.locationLabel, dest, "mappin.and.ellipse") }
            row("Status", current.status.label(for: current.kind), current.status.systemImage(for: current.kind))
            if current.kind.isTravel, let transport = current.transportation?.nilIfBlank {
                row("Transportation", transport, "car")
            }
            if let budget = TripFormat.money(current.budget) { row("Budget", budget, "dollarsign.circle") }
        }
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Reservations

    private var reservationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            // "Bookings" for a party or dinner: venue, catering, tickets — not flights.
            sectionHeader(current.kind.isTravel ? "Reservations" : "Bookings") {
                Menu {
                    Button("Paste confirmation…", systemImage: "doc.on.clipboard") {
                        showPasteReservation = true
                    }
                    Divider()
                    ForEach(current.kind.bookingTypes, id: \.self) { type in
                        Button(type.label, systemImage: type.systemImage) {
                            editingReservation = Reservation(familyID: current.familyID,
                                                             tripID: current.id, type: type)
                        }
                    }
                } label: { Image(systemName: "plus.circle.fill").font(.title3) }
                .accessibilityLabel("Add booking")
            }

            if detail.reservations.isEmpty {
                emptyHint(current.kind.isTravel
                          ? "No flights, lodging, or bookings yet."
                          : "No bookings yet — venue, catering, rentals.")
            } else {
                ForEach(detail.reservationsByType, id: \.type) { group in
                    ForEach(group.items) { res in
                        ReservationCard(reservation: res)
                            .onTapGesture { editingReservation = res }
                            .contextMenu {
                                Button("Edit") { editingReservation = res }
                                if res.startAt != nil {
                                    Button("Add to Calendar", systemImage: "calendar.badge.plus") {
                                        Task { await addToCalendar(res) }
                                    }
                                }
                                Button("Delete", role: .destructive) {
                                    Task { await detail.deleteReservation(res) }
                                }
                            }
                    }
                }
            }
        }
    }

    // MARK: Itinerary

    private var itinerarySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(current.kind.isTravel ? "Itinerary" : "Schedule") {
                Button {
                    editingActivity = ItineraryEditContext(
                        activity: nil, fromDayID: nil,
                        date: current.departDate ?? detail.itineraryTimeline.first?.date ?? Date())
                } label: { Image(systemName: "plus.circle.fill").font(.title3) }
                .accessibilityLabel("Add activity")
            }

            if !detail.hasItinerary {
                emptyHint(current.kind.isTravel
                          ? "Plan a day-by-day schedule."
                          : "Plan the schedule — when things happen.")
            } else {
                ForEach(detail.itineraryTimeline) { group in
                    ItineraryDayTimeline(
                        group: group,
                        dayNumber: dayNumber(for: group.date),
                        onTap: { entry in
                            editingActivity = ItineraryEditContext(
                                activity: entry.activity, fromDayID: entry.dayID, date: group.date)
                        },
                        onDelete: { entry in
                            Task { await detail.deleteActivity(id: entry.activity.id, fromDayID: entry.dayID) }
                        },
                        onReorder: { ids, target in
                            Task { await detail.reorderDay(date: group.date, moving: ids, before: target.activity.id) }
                        })
                }
            }
        }
    }

    /// "Day N" relative to the trip's departure (1-based); nil for a someday trip.
    private func dayNumber(for date: Date) -> Int? {
        guard let depart = current.departDate else { return nil }
        let cal = Calendar.current
        let n = cal.dateComponents([.day], from: cal.startOfDay(for: depart),
                                   to: cal.startOfDay(for: date)).day ?? 0
        return n >= 0 ? n + 1 : nil
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Notes").font(.title3.bold())
            NavigationLink { TripNotesEditorView(trip: current) } label: {
                HStack {
                    Image(systemName: "note.text").foregroundStyle(Theme.Colors.brand)
                    Text(notesPreview ?? (current.kind.isTravel ? "Add trip notes" : "Add notes"))
                        .foregroundStyle(notesPreview == nil ? .secondary : .primary)
                        .lineLimit(2)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding()
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
    }

    /// Nil only when there are no notes: notes Horizon can't read, or with no
    /// text block (a table, a bookmark from Carousel), still exist and must not
    /// read as "Add trip notes".
    private var notesPreview: String? {
        if current.notesUnreadable { return "Notes saved in Carousel · edit them there" }
        guard let notes = current.notesContent, !notes.isEmpty else { return nil }
        return notes.first { ($0.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) }?.text
            ?? "Trip notes"
    }

    private var somedayCallout: some View {
        VStack(spacing: 10) {
            Label("This is a someday trip", systemImage: "sparkles").font(.headline)
            Text("Add dates to move it into your upcoming trips.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Add dates") { openEditor() }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity).padding()
        .background(Color.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Helpers

    private func duplicate() async {
        // Carry the plan kind across: without it Trip's initializer defaults to
        // .trip, so "Duplicate party" produced a *trip* — travel-only sections
        // (packing, passports, transportation) came back and the RSVP guest list
        // silently became the travelers strip.
        var copy = Trip(familyID: current.familyID, name: current.name + " (copy)",
                        kind: current.kind,
                        destination: current.destination, destinationID: current.destinationID,
                        travelers: current.travelers, transportation: current.transportation,
                        status: .planning, budget: current.budget, placeID: current.placeID)
        // Nights-or-days travels with the copy: next year's festival is a festival.
        copy.overnight = current.overnight
        guard await trips.save(copy) else { return }
        await detail.copyReusableItems(to: copy.id)
        dismiss()
    }

    private var destinationName: String? {
        trips.destination(for: current)?.name ?? current.destination?.nilIfBlank
    }

    /// Everything with a location, for one combined trip map: reservations +
    /// every itinerary stop (falling back to the destination if nothing else).
    /// First linked place with a usable location — used for the forecast so we
    /// geocode a real place, not the free-text destination.
    private var weatherPlace: Place? {
        for tp in detail.tripPlaces.sorted(by: { $0.sort < $1.sort }) {
            if let p = trips.places.first(where: { $0.id == tp.placeID }),
               p.latitude != nil || p.address?.nilIfBlank != nil {
                return p
            }
        }
        // Fall back to the destination's saved location, so any trip using that
        // destination knows where it is.
        if let dest = trips.destination(for: current), let pid = dest.placeID,
           let p = trips.places.first(where: { $0.id == pid }),
           p.latitude != nil || p.address?.nilIfBlank != nil {
            return p
        }
        return nil
    }

    private var mapEntries: [(name: String, address: String, systemImage: String)] {
        var out: [(String, String, String)] = []
        for r in detail.reservations {
            if let addr = r.address?.nilIfBlank {
                out.append((r.title, addr, r.type.systemImage))
            }
        }
        for tp in detail.tripPlaces {
            if let place = trips.places.first(where: { $0.id == tp.placeID }),
               let addr = place.address?.nilIfBlank {
                out.append((place.name, addr, place.categoryIcon))
            }
        }
        for day in detail.itinerary {
            for act in day.activities {
                if let loc = act.locationName?.nilIfBlank {
                    out.append((act.title.nilIfBlank ?? loc, loc, "mappin"))
                }
            }
        }
        if out.isEmpty, let dest = destinationName {
            out.append((dest, dest, "mappin.and.ellipse"))
        }
        return out.map { (name: $0.0, address: $0.1, systemImage: $0.2) }
    }

    private func sectionHeader<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack {
            Text(title).font(.title3.bold())
            Spacer()
            trailing().tint(Theme.Colors.brand)
        }
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding().background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private func row(_ title: String, _ value: String, _ icon: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                Label(title, systemImage: icon).foregroundStyle(.secondary)
                Spacer()
                Text(value).multilineTextAlignment(.trailing)
            }
            .padding(.horizontal).padding(.vertical, 12)
            Divider().padding(.leading)
        }
    }
}

// MARK: - Layout

/// Where a tabletop fold cuts a view, from the system's active division regions
/// (frames in the view's own space). Only a band that runs across the view and
/// leaves a usable half above and below counts; a vertical fold (book posture)
/// is left to `TripColumnsLayout`. Pure, so it is unit-tested without a Duo.
struct TabletopFold: Equatable {
    /// Height of the half above the fold.
    let upperHeight: CGFloat
    /// Height of the fold band itself, kept empty.
    let bandHeight: CGFloat

    /// Smallest half worth laying content into.
    static let minHalf: CGFloat = 160

    init?(bands: [CGRect], in size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        for frame in bands {
            let band = frame.intersection(bounds)
            guard !band.isNull, band.width > band.height,
                  band.width >= bounds.width * 0.9,
                  band.minY >= Self.minHalf,
                  bounds.maxY - band.maxY >= Self.minHalf else { continue }
            upperHeight = band.minY
            bandHeight = band.height
            return
        }
        return nil
    }
}

/// Trip detail's three bands: A (who, where, weather), B (the plan: reservations +
/// itinerary), C (notes, todos, packing, money, documents, links).
///
/// Stacked — a phone, or any column too narrow for two — they run A, B, C, the
/// order the screen has always read in. Side by side, B sits in its own column
/// beside A-over-C, so the itinerary is next to the details instead of below them.
///
/// The size class decides whether columns are WANTED (`allowsColumns`); the
/// column minimum only decides whether they FIT in this particular pane. That
/// second check is needed because a regular-width split-view detail pane can be
/// as narrow as a phone (iPad portrait with the list showing, the Duo), and two
/// 250pt columns of reservation cards would be worse than one.
///
/// A `Layout` rather than an if/else between two view trees: the same three
/// subviews are only placed differently, so crossing the threshold (rotation,
/// Stage Manager, the Duo folding) keeps every section's state.
struct TripColumnsLayout: Layout {
    var allowsColumns: Bool
    var spacing: CGFloat = 20
    /// Narrowest a column may be: a phone's content width.
    var minColumn: CGFloat = 340

    static let stackedMax: CGFloat = 672
    static let wideMax: CGFloat = 1120

    private func sideBySide(_ width: CGFloat) -> Bool {
        allowsColumns && width >= minColumn * 2 + spacing
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposed = proposal.width ?? Self.stackedMax
        let width = proposed.isFinite ? proposed : Self.stackedMax
        if subviews.count == 3, sideBySide(width) {
            let column = ProposedViewSize(width: (width - spacing) / 2, height: nil)
            let left = subviews[0].sizeThatFits(column).height + spacing
                + subviews[2].sizeThatFits(column).height
            let right = subviews[1].sizeThatFits(column).height
            return CGSize(width: width, height: max(left, right))
        }
        let column = ProposedViewSize(width: min(width, Self.stackedMax), height: nil)
        let heights = subviews.map { $0.sizeThatFits(column).height }
        return CGSize(width: width,
                      height: heights.reduce(0, +) + spacing * CGFloat(max(heights.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if subviews.count == 3, sideBySide(bounds.width) {
            let w = (bounds.width - spacing) / 2
            let column = ProposedViewSize(width: w, height: nil)
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: column)
            let aHeight = subviews[0].sizeThatFits(column).height
            subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.minY + aHeight + spacing),
                              anchor: .topLeading, proposal: column)
            subviews[1].place(at: CGPoint(x: bounds.minX + w + spacing, y: bounds.minY),
                              anchor: .topLeading, proposal: column)
            return
        }
        let w = min(bounds.width, Self.stackedMax)
        let column = ProposedViewSize(width: w, height: nil)
        let x = bounds.minX + (bounds.width - w) / 2
        var y = bounds.minY
        for subview in subviews {
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: column)
            y += subview.sizeThatFits(column).height + spacing
        }
    }
}

// MARK: - Cards

private struct ReservationCard: View {
    let reservation: Reservation

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: reservation.type.systemImage)
                .font(.title3).foregroundStyle(Theme.Colors.brand)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(reservation.title).font(.headline)
                if let when = whenText { Text(when).font(.caption).foregroundStyle(.secondary) }
                if let conf = reservation.confirmationNumber?.nilIfBlank {
                    Text("Conf: \(conf)").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let cost = TripFormat.money(reservation.costDollars) {
                Text(cost).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding().background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }

    private var whenText: String? {
        guard let start = reservation.startAt else { return nil }
        let s = start.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        if let end = reservation.endAt {
            // Include the end date when check-out is on a different day (a
            // multi-night stay), otherwise just the time.
            let e = Calendar.current.isDate(start, inSameDayAs: end)
                ? end.formatted(.dateTime.hour().minute())
                : end.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            return "\(s) → \(e)"
        }
        return s
    }
}

