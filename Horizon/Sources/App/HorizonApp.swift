import SwiftUI
import SupabaseSessionKit

@main
struct HorizonApp: App {
    @State private var auth: AuthSession
    @State private var storedSession: StoredSessionWatch
    @State private var family: FamilyStore
    @State private var trips: TripsStore
    @State private var travelNotes = TravelNotesStore()
    @State private var dates = DateNightsStore()
    @State private var dateMovies = DateMoviesStore()
    @State private var events = EventsStore()
    @State private var packingTemplates = PackingTemplatesStore()
    @State private var travelerProfiles = TravelerProfilesStore()
    @State private var dashboard = DashboardStore()
    @State private var tripMode = TripModeStore()
    @State private var tripSetup = TripSetupStore()
    @State private var myPacking = MyPackingStore()
    @State private var deepLink: DeepLinkRouter

    init() {
        // Made here, not inline, so App Intents share the UI's stores (horizon#6).
        let family = FamilyStore(), trips = TripsStore(), deepLink = DeepLinkRouter()
        let auth = horizonAuth, storedSession = horizonStoredSession
        _auth = State(initialValue: auth)
        _storedSession = State(initialValue: storedSession)
        _family = State(initialValue: family)
        _trips = State(initialValue: trips)
        _deepLink = State(initialValue: deepLink)
        IntentStores.auth = auth
        IntentStores.storedSession = storedSession
        IntentStores.family = family
        IntentStores.trips = trips
        IntentStores.deepLink = deepLink
        // Follow the auth events from launch, as the old AuthStore did from its init: an App
        // Intent can run before RootView has ever drawn.
        auth.start()
        storedSession.start()

        // Give the shared image disk cache real capacity so photos are fetched
        // once and never re-egress on re-render/scroll (the egress-runaway fix).
        HorizonImageLoader.configureSharedCache()
        #if DEBUG
        // `-horizonPerfDump YES`: request and load counts 10 s after launch (horizon#2).
        PerfProbe.scheduleLaunchDump()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(Theme.Colors.brand)
                .environment(auth)
                .environment(storedSession)
                .environment(family)
                .environment(trips)
                .environment(travelNotes)
                .environment(dates)
                .environment(dateMovies)
                .environment(events)
                .environment(packingTemplates)
                .environment(travelerProfiles)
                .environment(dashboard)
                .environment(tripMode)
                .environment(tripSetup)
                .environment(myPacking)
                .environment(deepLink)
        }
        #if targetEnvironment(macCatalyst)
        .defaultSize(width: 1100, height: 800)
        #endif
    }
}
