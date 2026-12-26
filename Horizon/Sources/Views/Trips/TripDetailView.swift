import SwiftUI
import PhotosUI
import AppShellKit
import UIKit

struct TripDetailView: View {
    let trip: Trip
    @Environment(TripsStore.self) private var trips
    @Environment(FamilyStore.self) private var family
    @Environment(TravelerProfilesStore.self) private var travelerProfiles
    @Environment(EventsStore.self) private var events
    @Environment(TripModeStore.self) private var tripMode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
    /// The booking whose detail sheet is up (card tap), and the editor it hands off to.
    @State private var viewingReservation: Reservation?
    @State private var pendingEdit: Reservation?
    @State private var deletingReservation: Reservation?
    /// A pasted booking waiting for the paste sheet to finish closing, then
    /// opened in the editor from that sheet's `onDismiss` (no timed wait).
    @State private var pendingReview: Reservation?
    @State private var editingActivity: ItineraryEditContext?
    @State private var coverItem: PhotosPickerItem?
    /// "Add cover" (no cover yet) raises this; the picker is `.photosPicker(isPresented:)`.
    @State private var showCoverPicker = false
    /// The selected tab where there is no `ShellContinuity` (the deep-link sheet).
    @State private var localTab: TripPageTab = .overview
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

    // MARK: Tabs (redesign T1)

    /// The remembered tab for this plan (`ShellContinuity`, so it survives a fold, a sidebar
    /// remount and a tab switch); a local copy where the page is hosted outside `MainTabView`.
    private var selectedTab: TripPageTab {
        continuity?.tripTab(for: trip.id) ?? localTab
    }

    private func select(_ tab: TripPageTab) {
        if let continuity { continuity.setTripTab(tab, for: trip.id) } else { localTab = tab }
    }

    private var tabRail: some View {
        TripTabRail(tabs: TripPageTab.tabs(for: current.kind), selected: selectedTab, select: select)
    }

    private var pageHeader: some View {
        TripHeader(trip: current, destination: destinationName,
                   avatarURL: { name in family.members.first { $0.name == name }?.avatarURL },
                   coverItem: $coverItem, showCoverPicker: $showCoverPicker, bannerAspect: $bannerAspect,
                   onReframe: { showCoverCrop = true },
                   onAddDates: { openEditor() },
                   onEditStartTime: { editingStartTime = true },
                   onShowPeople: { select(.overview) })
    }

    /// Unknown is not empty: until the per-trip fetch has published its core rows the tabs that
    /// read it show a skeleton, and a failed first load shows a failed card with Try again.
    private var pageState: LoadState {
        #if DEBUG
        switch DemoMode.state {
        case .loading?: return .loading
        case .failed?: return .failed("Couldn't load this plan.")
        default: break
        }
        #endif
        if detail.hasLoaded { return .loaded }
        if detail.loadFailed { return .failed("Couldn't load this plan. Check your connection and try again.") }
        return .loading
    }

    /// Two columns inside a tab need a regular-width pane and a text size below the accessibility sizes.
    private var wantsColumns: Bool {
        horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
    }

    @ViewBuilder private func tabBody(_ tab: TripPageTab) -> some View {
        if tab.needsDetail {
            let state = pageState
            switch state {
            case .loaded, .empty:
                tabContent(tab)
            case .loading:
                SkeletonCards().padding(.horizontal, -Theme.Spacing.m)
            case .failed:
                LoadStateView(state: state, retry: { Task { await detail.load(joining: false) } },
                              empty: { EmptyView() }) { EmptyView() }
            }
        } else {
            tabContent(tab)
        }
    }

    @ViewBuilder private func tabContent(_ tab: TripPageTab) -> some View {
        switch tab {
        case .overview:  overviewTab
        case .itinerary: itineraryTab
        case .pack:      packTab
        case .money:     TripMoneySection(store: detail, trip: current, familyID: current.familyID)
        case .files:     filesTab
        }
    }

    /// People, passport, overview rows | Trip Mode, Trip setup, weather.
    private var overviewTab: some View {
        TripColumnsLayout(allowsColumns: wantsColumns) {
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
            }
            VStack(spacing: 20) {
                TripModeCard(trip: current)
                TripSetupSection(trip: current)
                TripWeatherSection(
                    trip: current,
                    destinationName: trips.destination(for: current)?.name ?? current.destination,
                    place: weatherPlace)
            }
        }
    }

    /// Bookings over map and places | itinerary.
    private var itineraryTab: some View {
        TripColumnsLayout(allowsColumns: wantsColumns) {
            reservationsSection
            itinerarySection
            VStack(spacing: 20) { mapAndPlaces }
        }
    }

    /// Packing (travel only) | checklist.
    private var packTab: some View {
        TripColumnsLayout(allowsColumns: wantsColumns) {
            // Packing is trip-only: a party/gathering doesn't pack a suitcase.
            if current.kind.isTravel {
                TripPackingSection(store: detail, trip: current)
            }
            TripTodosSection(store: detail, familyID: current.familyID, kind: current.kind)
        }
    }

    /// Notes and photos | travel documents and links.
    private var filesTab: some View {
        TripColumnsLayout(allowsColumns: wantsColumns) {
            VStack(spacing: 20) {
                notesSection
                photosSection
            }
            VStack(spacing: 20) {
                // Travel Documents are trip-only — passports/boarding passes.
                if current.kind.isTravel {
                    TripDocumentsSection(store: detail, familyID: current.familyID)
                }
                TripLinksSection(store: detail, kind: current.kind)
            }
        }
    }

    /// Memories and Mood Board (also in the More menu).
    private var photosSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Photos").font(.title3.bold())
            FlowLayout(spacing: 10) {
                Button { showMemories = true } label: {
                    Label("Memories", systemImage: "photo.on.rectangle.angled")
                        .frame(minHeight: 32)
                }
                Button { showMoodBoard = true } label: {
                    Label("Mood Board", systemImage: "square.grid.2x2")
                        .frame(minHeight: 32)
                }
            }
            .buttonStyle(.bordered)
            .tint(DataKind.photo.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var mapAndPlaces: some View {
        if !mapEntries.isEmpty { TripMapView(entries: mapEntries) }
        TripPlacesSection(store: detail, familyID: current.familyID, isTravel: current.kind.isTravel)
    }

    /// On an iPhone Duo held half-open like a laptop (tabletop), the fold is a
    /// horizontal division band across this view: the tab rail and the selected tab
    /// go on the upper half, and below it the header, then every other tab's
    /// content, scrolling. The decision comes only from the system's reserved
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

    /// Every section stays reachable: the selected tab above the fold, and below it the
    /// header and the other four tabs' content in order.
    private func tabletopLayout(_ fold: TabletopFold) -> some View {
        let tab = selectedTab
        return VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    tabRail
                    tabBody(tab)
                }
                .padding()
            }
            .frame(height: fold.upperHeight)
            Color.clear.frame(height: fold.bandHeight)
            ScrollView {
                VStack(spacing: 20) {
                    pageHeader
                    ForEach(TripPageTab.tabs(for: current.kind).filter { $0 != tab }) { other in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(other.title).font(.title3.bold())
                            tabBody(other)
                        }
                    }
                }
                .padding()
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// One vertical ScrollView per tab (so a later tab can host a List): the header scrolls away
    /// and the tab rail pins under the nav bar.
    private var standardLayout: some View {
        let tab = selectedTab
        // Readable width: one column is capped at 672 so the trip reads like a
        // document, not a phone screen pulled wide. Two columns get a wider cap,
        // still short of edge-to-edge on a 13" landscape iPad.
        let maxWidth = horizontalSizeClass == .regular ? TripColumnsLayout.wideMax : TripColumnsLayout.stackedMax
        return ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                pageHeader
                    .padding(.horizontal)
                    .padding(.top, Theme.Spacing.s)
                    .frame(maxWidth: maxWidth)
                    .frame(maxWidth: .infinity)
                Section {
                    VStack(spacing: 0) { tabBody(tab) }
                        .padding(.horizontal)
                        .padding(.top, Theme.Spacing.m)
                        .padding(.bottom, Theme.Spacing.l)
                        .frame(maxWidth: maxWidth)
                        .frame(maxWidth: .infinity)
                } header: {
                    tabRail
                        .padding(.top, Theme.Spacing.s)
                        .frame(maxWidth: maxWidth)
                        .frame(maxWidth: .infinity)
                        .background(Theme.Colors.background)
                }
            }
        }
        .id(tab)
    }

    var body: some View {
        coverUpload(foldAwareContent.background(Theme.Colors.background))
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
        .foldSafeSheet(item: $viewingReservation, aboveShell: editsAboveShell,
                       onDismiss: openPendingEdit) { res in
            BookingDetailView(
                reservation: res, tripName: current.name,
                screenshots: detail.documents.filter { $0.reservationID == res.id && $0.isImage },
                onEdit: {
                    // The editor opens from this sheet's onDismiss (no timed wait).
                    pendingEdit = res
                    viewingReservation = nil
                },
                onDelete: { await detail.deleteReservation(res) })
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

    /// A booking detail's Edit: opens the editor once the detail sheet has finished closing.
    private func openPendingEdit() {
        guard let res = pendingEdit else { return }
        pendingEdit = nil
        editingReservation = res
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

    // MARK: Cover upload

    /// The picker for "Add cover" (a flag set by the header's Button, never a picker under the
    /// banner) and the upload of a chosen photo. Change on a cover is its own PhotosPicker.
    private func coverUpload<V: View>(_ content: V) -> some View {
        content
            .photosPicker(isPresented: $showCoverPicker, selection: $coverItem, matching: .images)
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

    // MARK: Overview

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
                Menu { addBookingItems } label: { Image(systemName: "plus.circle.fill").font(.title3) }
                    .accessibilityLabel("Add booking")
            }

            if detail.reservations.isEmpty {
                emptyHint(current.kind.isTravel
                          ? "No flights, lodging, or bookings yet."
                          : "No bookings yet — venue, catering, rentals.")
                Menu { addBookingItems } label: {
                    Label("Add booking", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(Theme.Spacing.m)
                        .foregroundStyle(DataKind.booking.color)
                        .background(DataKind.booking.tint,
                                    in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                }
            } else {
                let shots = screenshotCounts
                ForEach(BookingGrouping.groups(detail.reservations)) { group in
                    BookingCard(group: group, screenshotCounts: shots, actions: bookingActions)
                }
            }
        }
        // One dialog for every delete from a card's menu (the detail sheet has its own).
        .confirmDelete(item: $deletingReservation,
                       title: { "Delete \($0.title.nilIfBlank ?? $0.type.label)?" },
                       message: { _ in "It is removed from this plan, along with its check-in and check-out on the itinerary. This can't be undone." }) { res in
            Task { await detail.deleteReservation(res) }
        }
    }

    @ViewBuilder private var addBookingItems: some View {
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
    }

    /// Image documents attached to each booking (the "N screenshots" chip).
    private var screenshotCounts: [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for doc in detail.documents where doc.isImage {
            if let id = doc.reservationID { counts[id, default: 0] += 1 }
        }
        return counts
    }

    private var bookingActions: BookingActions {
        BookingActions(
            open: { viewingReservation = $0 },
            edit: { editingReservation = $0 },
            addToCalendar: { res in Task { await addToCalendar(res) } },
            copyConfirmation: { UIPasteboard.general.string = $0 },
            directions: { openURL($0) },
            delete: { deletingReservation = $0 })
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

/// Trip detail's tab content in columns. Stacked (a phone, a pane under 640 pt, or an
/// accessibility text size: `allowsColumns` false) every child runs top to bottom.
///
/// Side by side: with three children the first sits over the third in the left column and the
/// second fills the right (itinerary tab: bookings over map and places | itinerary); with two,
/// one column each. Any other count stacks.
///
/// The size class and text size decide whether columns are WANTED (`allowsColumns`); the
/// column minimum only decides whether they FIT in this particular pane (a regular-width
/// split-view detail pane can be as narrow as a phone: iPad portrait with the list showing,
/// the Duo).
///
/// A `Layout` rather than an if/else between two view trees: the same subviews are only
/// placed differently, so crossing the threshold (rotation, Stage Manager, the Duo folding)
/// keeps every section's state.
struct TripColumnsLayout: Layout {
    var allowsColumns: Bool
    var spacing: CGFloat = 20
    /// Narrowest a column may be. 310 x 2 + spacing = 640 pt of pane (T1; was 700).
    var minColumn: CGFloat = 310

    static let stackedMax: CGFloat = 672
    static let wideMax: CGFloat = 1120

    private func sideBySide(_ width: CGFloat, count: Int) -> Bool {
        (count == 2 || count == 3) && allowsColumns && width >= minColumn * 2 + spacing
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposed = proposal.width ?? Self.stackedMax
        let width = proposed.isFinite ? proposed : Self.stackedMax
        if sideBySide(width, count: subviews.count) {
            let column = ProposedViewSize(width: (width - spacing) / 2, height: nil)
            if subviews.count == 3 {
                let left = subviews[0].sizeThatFits(column).height + spacing
                    + subviews[2].sizeThatFits(column).height
                let right = subviews[1].sizeThatFits(column).height
                return CGSize(width: width, height: max(left, right))
            }
            let h = subviews.map { $0.sizeThatFits(column).height }.max() ?? 0
            return CGSize(width: width, height: h)
        }
        let column = ProposedViewSize(width: min(width, Self.stackedMax), height: nil)
        let heights = subviews.map { $0.sizeThatFits(column).height }
        return CGSize(width: width,
                      height: heights.reduce(0, +) + spacing * CGFloat(max(heights.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if sideBySide(bounds.width, count: subviews.count) {
            let w = (bounds.width - spacing) / 2
            let column = ProposedViewSize(width: w, height: nil)
            if subviews.count == 3 {
                subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: column)
                let aHeight = subviews[0].sizeThatFits(column).height
                subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.minY + aHeight + spacing),
                                  anchor: .topLeading, proposal: column)
                subviews[1].place(at: CGPoint(x: bounds.minX + w + spacing, y: bounds.minY),
                                  anchor: .topLeading, proposal: column)
            } else {
                subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: column)
                subviews[1].place(at: CGPoint(x: bounds.minX + w + spacing, y: bounds.minY),
                                  anchor: .topLeading, proposal: column)
            }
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

