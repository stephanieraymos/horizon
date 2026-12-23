import SwiftUI

/// What an account-scoped publisher (the widget snapshot, the Spotlight index)
/// may do right now. Pure, so the cold-launch rule is unit-tested.
///
/// Until the stored session has been read at launch (`StoredSessionWatch.authResolved`)
/// "no session" means "not known yet", not "signed out": clearing then wiped the
/// widget and Spotlight on every cold launch. Only a resolved, signed-out state
/// clears. A stored session the launch could not refresh (offline,
/// `StoredSessionWatch.storedSessionUnavailable`) is not signed out either: keep what is there.
enum AccountPublishGate: Equatable {
    case clear, wait, publish

    static func decide(authResolved: Bool, sessionUnavailable: Bool,
                       signedIn: Bool, loaded: Bool) -> AccountPublishGate {
        guard authResolved, !sessionUnavailable else { return .wait }
        guard signedIn else { return .clear }
        return loaded ? .publish : .wait
    }
}

/// An invisible view RootView hangs in its background so the widget snapshot
/// follows the loaded rows (horizon#3). It owns the store observation itself:
/// rebuilding the Countdowns list here, rather than in RootView's body, keeps a
/// trip edit from re-evaluating the whole shell.
///
/// Publishes only once EVERY source it reads (trips, countdowns, the family
/// roster for birthdays) has loaded: a trips-only snapshot would show a trip as
/// "next" while a sooner countdown or birthday was still loading. Writes the
/// signed-out snapshot only when auth has resolved to no account.
struct WidgetPublisher: View {
    /// False while signed out (RootView's `showsApp`).
    let isShowingAccount: Bool
    /// False until the launch read of the stored session (`StoredSessionWatch.authResolved`).
    let authResolved: Bool
    /// A stored session the launch could not refresh (`StoredSessionWatch.storedSessionUnavailable`).
    let sessionUnavailable: Bool

    @Environment(FamilyStore.self) private var family
    @Environment(TripsStore.self) private var trips
    @Environment(EventsStore.self) private var events
    @Environment(TripModeStore.self) private var tripMode
    @AppStorage("events.showBirthdays") private var showBirthdays = true
    @AppStorage("events.showHolidays") private var showHolidays = true
    @Environment(\.scenePhase) private var scenePhase

    private enum Output: Equatable {
        case signedOut
        case waiting
        case items([HorizonWidgetSnapshot.Item], HorizonWidgetSnapshot.TripMode?)
    }

    private var output: Output {
        var loaded = trips.hasLoaded && events.hasLoaded && family.hasLoaded
        #if DEBUG
        if DemoMode.isActive { loaded = true }
        #endif
        switch AccountPublishGate.decide(authResolved: authResolved, sessionUnavailable: sessionUnavailable,
                                         signedIn: isShowingAccount, loaded: loaded) {
        case .clear:   return .signedOut
        case .wait:    return .waiting
        case .publish: break
        }
        let list = CountdownBuilder.build(
            trips: trips.trips, events: events.events, birthdays: family.birthdayEvents,
            destinationName: { trips.destination(for: $0)?.name ?? $0.destination?.nilIfBlank },
            showBirthdays: showBirthdays, showHolidays: showHolidays)
        // Not gated on Trip Mode having loaded: a failed load is `unknown`, which carries the last
        // published field forward (never blanks it, never reloads on its own); the countdowns still show.
        let mode = WidgetSync.tripModeField(state: tripMode.state(trips: trips, family: family),
                                            trips: trips.trips, previous: HorizonWidgetSnapshot.read()?.tripMode)
        return .items(WidgetSync.items(from: list), mode)
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: output, initial: true) { _, out in send(out) }
            // Same rows, but re-stamps a snapshot that is getting old so the
            // widget doesn't call fresh data stale (the write skips a no-op).
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { send(output) }
            }
    }

    private func send(_ out: Output) {
        switch out {
        case .signedOut:        WidgetSync.clear()
        case .waiting:          break
        case .items(let items, let mode): WidgetSync.publish(items: items, tripMode: mode)
        }
    }
}
