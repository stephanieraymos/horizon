import SwiftUI
import BiometricAuth
import Observation
import SupabaseSessionKit

/// Handles `horizon://trip/<uuid>` and `horizon://event/<uuid>` deep links
/// (shared trip / standalone-event links, e.g. from Solstice's Horizon overlay).
/// Setting `pendingTripID` / `pendingEventID` makes RootView present that item,
/// from any tab.
@Observable
@MainActor
final class DeepLinkRouter {
    var pendingTripID: UUID?
    var pendingEventID: UUID?
    /// A People birthday (`horizon://birthday/<member id>`): it has no `fam_events` row.
    var pendingBirthdayMemberID: UUID?

    func handle(_ url: URL) {
        guard url.scheme == "horizon",
              let last = url.pathComponents.last, let id = UUID(uuidString: last) else { return }
        switch url.host {
        case "trip":  pendingTripID = id
        case "event": pendingEventID = id
        case "birthday": pendingBirthdayMemberID = id
        default:      break
        }
    }

    /// A shareable link to a plan/trip.
    static func link(forTrip id: UUID) -> URL? {
        URL(string: "horizon://trip/\(id.uuidString)")
    }

    /// A link to a People birthday, which is synthesized from the member and has no event row.
    static func link(forBirthdayOf memberID: UUID) -> URL? {
        URL(string: "horizon://birthday/\(memberID.uuidString)")
    }

    /// A shareable link to a standalone event / key date / birthday countdown.
    static func link(forEvent id: UUID) -> URL? {
        URL(string: "horizon://event/\(id.uuidString)")
    }
}

/// A countdown opened from a link, in a sheet: its detail with a Done button.
private struct DeepLinkedCountdown: View {
    let event: FamilyEvent
    let isFromPeople: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CountdownDetailView(event: event, isFromPeople: isFromPeople)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel()
                    }
                }
        }
    }
}

struct RootView: View {
    @Environment(AuthSession.self) private var auth
    @Environment(StoredSessionWatch.self) private var storedSession
    @Environment(FamilyStore.self) private var family
    @Environment(TripsStore.self) private var trips
    @Environment(TravelNotesStore.self) private var travelNotes
    @Environment(EventsStore.self) private var events
    @Environment(DateNightsStore.self) private var dates
    @Environment(DateMoviesStore.self) private var dateMovies
    @Environment(PackingTemplatesStore.self) private var packingTemplates
    @Environment(TravelerProfilesStore.self) private var travelerProfiles
    @Environment(DashboardStore.self) private var dashboard
    @Environment(TripModeStore.self) private var tripMode
    @Environment(TripSetupStore.self) private var tripSetup
    @Environment(MyPackingStore.self) private var myPacking
    @Environment(DeepLinkRouter.self) private var deepLink
    @Environment(\.scenePhase) private var scenePhase

    /// Whose rows the stores were loaded for. A different value at the next
    /// `.task(id:)` is a sign-out or an account switch (horizon#2).
    @State private var loadedFor: UUID?
    /// What the shell has open, pushed or half-typed (horizon#9). Owned here so an
    /// account change clears it with the stores.
    @State private var continuity = ShellContinuity()
    /// The role couldn't be read and this device doesn't remember one: offer a retry.
    @State private var accessFailed = false
    #if DEBUG
    /// `-HorizonDemo -HorizonDraftReview`: the AI review screen for a screenshot.
    @State private var showsDraftReviewStub = DemoMode.showsDraftReview
    #endif

    /// Debug-only: `-HorizonDemo` shows the app on sample data without signing in.
    private var showsApp: Bool {
        #if DEBUG
        if DemoMode.isActive { return true }
        #endif
        return auth.isSignedIn
    }

    /// The launch read of the stored session has happened; before it, a nil
    /// session is "unknown", not "signed out" (`AccountPublishGate`).
    private var authResolved: Bool {
        #if DEBUG
        if DemoMode.isActive { return true }
        #endif
        return storedSession.authResolved
    }

    private var biometric: BiometricSignIn { horizonBiometric }

    /// Admins get the app, everyone else their packing lists (`HorizonAccess`).
    private var access: HorizonAccess {
        #if DEBUG
        if DemoMode.isActive { return DemoMode.childRole == nil ? .full : .limited }
        #endif
        return HorizonAccess.decide(userID: auth.userID, member: family.currentMember,
                                    cached: AccessCache.role(for: auth.userID))
    }

    /// What the widget and Spotlight may show: plans, so only for the full app. An unknown role is
    /// "not known yet", like an unread session, and clears nothing.
    private var publishesPlans: Bool { showsApp && access == .full }
    private var publishResolved: Bool { authResolved && !(showsApp && access == .unknown) }

    private var screen: RootScreen {
        RootScreen.decide(signedIn: showsApp, access: access, authResolved: storedSession.authResolved,
                          storedSessionUnavailable: storedSession.storedSessionUnavailable,
                          hadStoredSessionAtLaunch: storedSession.hadStoredSessionAtLaunch)
    }

    // Deep links open plans, so only in the full app.
    private var pendingTrip: Trip? {
        guard access == .full else { return nil }
        return deepLink.pendingTripID.flatMap { id in trips.trips.first { $0.id == id } }
    }
    private var pendingEvent: FamilyEvent? {
        guard access == .full else { return nil }
        return deepLink.pendingEventID.flatMap { id in events.events.first { $0.id == id } }
    }
    private var pendingBirthday: FamilyEvent? {
        guard access == .full else { return nil }
        return deepLink.pendingBirthdayMemberID.flatMap { id in family.birthdayEvents.first { $0.id == id } }
    }

    /// The screen itself, apart from `body` so the compiler can type-check both.
    private var root: some View {
        Group {
            switch screen {
            case .app:       MainTabView(continuity: continuity)
            case .restoring: ProgressView()
            case .offline:   OfflineSessionView()
            case .signIn:    SignInView()
            case .limited:   MyPackingView()
            case .resolvingAccess: ResolvingAccessView(failed: accessFailed, retry: launchLoads)
            }
        }
        // The remembered role was out of date: nothing of the full app may stay behind.
        .onChange(of: access) { old, new in
            guard old == .full, new == .limited, loadedFor == auth.userID else { return }
            resetForAccountChange()
            Task { await limitedLoads() }  // the reset may have cancelled the first one
        }
    }

    var body: some View {
        root
        .task(id: auth.userID) {
            #if DEBUG
            if DemoMode.isActive {
                DemoMode.seed(family: family, trips: trips, events: events, tripMode: tripMode, tripSetup: tripSetup)
                DemoMode.seedDates(dates, family: family)
                DemoMode.seedTravelers(travelerProfiles, family: family)
                DemoMode.applyState(trips: trips, events: events, dates: dates)
                DemoMode.seedDashboard(dashboard, trips: trips)
                DemoMode.seedTemplates(packingTemplates, family: family)
                DemoMode.seedMyPacking(myPacking, trips: trips)
                DemoMode.applyRoute(trips: trips, continuity: continuity)
                return
            }
            #endif
            if loadedFor != auth.userID {
                if loadedFor != nil { resetForAccountChange() }
                loadedFor = auth.userID
            }
            guard auth.isSignedIn else { return }
            await launchLoads()
        }
        #if DEBUG
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { PerfProbe.scheduleForegroundDump() }
        }
        .sheet(isPresented: $showsDraftReviewStub) {
            if let trip = trips.trips.first {
                PasteReservationSheet(familyID: trip.familyID, tripID: trip.id,
                                      tripStart: trip.departDate, tripEnd: trip.returnDate,
                                      onReview: { _ in }, onImportMany: { _ in [] },
                                      debugStubReview: DemoMode.draftReviewStub(
                                        familyID: trip.familyID, tripID: trip.id, departs: trip.departDate))
            }
        }
        #endif
        .background { WidgetPublisher(isShowingAccount: publishesPlans, authResolved: publishResolved,
                                     sessionUnavailable: storedSession.storedSessionUnavailable) }
        .background { SpotlightPublisher(isShowingAccount: publishesPlans, authResolved: publishResolved,
                                        sessionUnavailable: storedSession.storedSessionUnavailable) }
        // Only for the account it was typed for, while that account is signed in.
        .biometricSignInOffer(biometric,
                              isAllowed: HorizonAuth.offerBelongs(biometric.offer?.email, to: auth.userEmail))
        // A failed save of that offer happens signed in, where SignInView can't show it.
        .onChange(of: biometric.message) { _, message in
            guard auth.isSignedIn, let message else { return }
            ActionErrors.shared.report(message)
            biometric.message = nil
        }
        .onOpenURL { deepLink.handle($0) }
        // Present a deep-linked trip from any tab once it's loaded.
        .sheet(item: Binding(
            get: { pendingTrip },
            set: { if $0 == nil { deepLink.pendingTripID = nil } }
        )) { trip in
            NavigationStack { TripDetailView(trip: trip) }
        }
        // A deep-linked countdown opens its detail (the live clock), not the editor; Edit is inside.
        .sheet(item: Binding(
            get: { pendingEvent },
            set: { if $0 == nil { deepLink.pendingEventID = nil } }
        )) { event in
            DeepLinkedCountdown(event: event, isFromPeople: false)
        }
        // A deep-linked People birthday opens its detail.
        .sheet(item: Binding(
            get: { pendingBirthday },
            set: { if $0 == nil { deepLink.pendingBirthdayMemberID = nil } }
        )) { event in
            DeepLinkedCountdown(event: event, isFromPeople: true)
        }
    }

    /// The launch loads, concurrently: Home's `.task` and the tab `.task`s run
    /// at the same moment and JOIN these flights (`LoadFlight`) instead of
    /// sending their own copies (horizon#2).
    private func launchLoads() async {
        // A refresh that failed would send every request as anon (RLS: empty
        // rows). A dead session signs out visibly; offline still tries the loads,
        // which keep what is on screen when they fail.
        guard await auth.validate() != .dead else { return }
        // The role comes first: nobody but an admin starts a trips, events or notes load. A remembered
        // admin doesn't wait; the family load inside `loadAll` checks the role again.
        if !access.loadsPlans {
            await family.refreshIfStale()
            if let failure = family.lastLoadFailure, SessionRules.isPermissionDenied(failure),
               await auth.recoverFromPermissionDenied(failure) {
                await family.load(joining: false)
            }
            accessFailed = access == .unknown
            guard access.loadsPlans else { return await limitedLoads() }
        }
        await loadAll(joining: true)
        guard access.loadsPlans else { return await limitedLoads() }
        // 42501: the requests ran without a live token. Refresh once and retry,
        // never on the old flight; nothing was blanked or stamped loaded.
        let denied = [trips.lastLoadFailure, events.lastLoadFailure, family.lastLoadFailure, tripMode.lastLoadFailure]
            .compactMap { $0 }
            .first { SessionRules.isPermissionDenied($0) }
        if let denied, await auth.recoverFromPermissionDenied(denied) {
            await loadAll(joining: false)
        }
    }

    /// All a packing-only account loads. Reminders about bookings set while this device showed the full
    /// app go too.
    private func limitedLoads() async {
        guard access == .limited else { return }
        await NotificationManager.sync(trips: [], reservations: [], dates: [], enabled: false)
        await myPacking.loadTrips()
    }

    private func loadAll(joining: Bool) async {
        if joining {
            async let f: Void = family.refreshIfStale()
            async let t: Void = trips.refreshIfStale()
            async let n: Void = travelNotes.refreshIfStale()
            async let e: Void = events.refreshIfStale()
            async let m: Void = tripMode.refreshIfStale()
            _ = await (f, t, n, e, m)
        } else {
            async let f: Void = family.load(joining: false)
            async let t: Void = trips.load(joining: false)
            async let n: Void = travelNotes.load(joining: false)
            async let e: Void = events.load(joining: false)
            async let m: Void = tripMode.load(joining: false)
            _ = await (f, t, n, e, m)
        }
    }

    /// Sign-out or a different account: no store keeps the old account's rows,
    /// and no load started before this may publish after it (`LoadEpoch`).
    private func resetForAccountChange() {
        LoadEpoch.bump()
        family.resetForAccountChange()
        trips.resetForAccountChange()      // includes the unsaved notes drafts
        travelNotes.resetForAccountChange()
        events.resetForAccountChange()
        dates.resetForAccountChange()
        dateMovies.resetForAccountChange()
        packingTemplates.resetForAccountChange()
        travelerProfiles.resetForAccountChange()
        dashboard.resetForAccountChange()
        tripMode.resetForAccountChange()   // overrides and attendee rows of the old account
        tripSetup.resetForAccountChange()  // the old account's setup ledger
        myPacking.resetForAccountChange()  // a child's own packing lists
        accessFailed = false
        continuity.resetForAccountChange() // open editor, queued sheets, pushes, the Notes draft
        ActionErrors.shared.clear()
        WidgetSync.clear()                 // the widget must not keep the old account's plans
        SpotlightIndex.clear()             // nor Spotlight its trips and places (horizon#6)
        HorizonImageLoader.purgeForAccountChange() // nor the image caches its private photos (horizon#2)
    }
}
