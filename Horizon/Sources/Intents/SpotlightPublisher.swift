import SwiftUI

/// Invisible, like `WidgetPublisher`: keeps Spotlight's trips and places in
/// step with the loaded rows (horizon#6) without RootView's body observing them.
/// Indexes only after a successful load, and clears only once auth has
/// resolved to signed out (`AccountPublishGate`), never on a cold launch.
struct SpotlightPublisher: View {
    let isShowingAccount: Bool
    let authResolved: Bool
    let sessionUnavailable: Bool

    @Environment(TripsStore.self) private var trips

    private struct Snapshot: Equatable {
        var authResolved: Bool
        var sessionUnavailable: Bool
        var signedIn: Bool
        var loaded: Bool
        var trips: [Trip]
        var places: [Place]
    }

    private var snapshot: Snapshot {
        Snapshot(authResolved: authResolved, sessionUnavailable: sessionUnavailable, signedIn: isShowingAccount, loaded: trips.hasLoaded, trips: trips.trips, places: trips.places)
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: snapshot, initial: true) { _, s in
                switch AccountPublishGate.decide(authResolved: s.authResolved, sessionUnavailable: s.sessionUnavailable,
                                                 signedIn: s.signedIn, loaded: s.loaded) {
                case .clear:   SpotlightIndex.clear()
                case .wait:    break
                case .publish:
                    SpotlightIndex.index(trips: s.trips, places: s.places,
                                         destinationName: { trips.destination(for: $0)?.name })
                }
            }
    }
}
