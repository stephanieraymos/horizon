import Foundation
import AppShellKit
#if canImport(WidgetKit)
import WidgetKit
#endif

/// App side of the Home Screen widget (horizon#3): turns the Countdowns list
/// into a `HorizonWidgetSnapshot`, writes it to the app group and asks WidgetKit
/// to reload. RootView calls `publish` whenever the loaded rows change and
/// `clear` on sign-out / account change, so the widget never shows another
/// account's plans.
///
/// Mac Catalyst has no widget (it is embedded for iOS only) and no app group
/// entitlement, so both calls are no-ops there.
@MainActor
enum WidgetSync {
    static func items(from countdowns: [Countdown], calendar: Calendar = .current) -> [HorizonWidgetSnapshot.Item] {
        countdowns.prefix(HorizonWidgetSnapshot.maxItems).map { c in
            let link: String?
            let endDay: String?
            switch c.source {
            case .plan(let t):
                link = DeepLinkRouter.link(forTrip: t.id)?.absoluteString
                endDay = t.returnDate.flatMap { calendar.isDate($0, inSameDayAs: c.date) ? nil : $0 }
                    .map { HorizonWidgetSnapshot.dayString($0, calendar: calendar) }
            case .countdown(let e):
                link = DeepLinkRouter.link(forEvent: e.id)?.absoluteString
                endDay = nil
            case .birthday(let e):
                // Synthesized from People (its id is the member's): opens the birthday detail.
                link = DeepLinkRouter.link(forBirthdayOf: e.id)?.absoluteString
                endDay = nil
            }
            return HorizonWidgetSnapshot.Item(
                id: c.id, title: c.title,
                day: HorizonWidgetSnapshot.dayString(c.date, calendar: calendar),
                endDay: endDay, badge: c.badge, systemImage: c.systemImage, link: link)
        }
    }

    /// The Trip Mode field of the snapshot for the trip she is away on, or nil (not away, or not known).
    static func tripMode(from away: TripModeAway?, trips: [Trip]) -> HorizonWidgetSnapshot.TripMode? {
        guard let away, let id = UUID(uuidString: away.tripID),
              let trip = trips.first(where: { $0.id == id }) else { return nil }
        return HorizonWidgetSnapshot.TripMode(
            tripID: away.tripID, title: trip.name,
            startDay: away.window.start, endDay: away.window.end,
            link: DeepLinkRouter.link(forTrip: id)?.absoluteString)
    }

    /// Unknown never removes a field already published (a failed load must not blank the widget);
    /// home removes it; away replaces it.
    static func tripModeField(state: TripModeState, trips: [Trip],
                              previous: HorizonWidgetSnapshot.TripMode?) -> HorizonWidgetSnapshot.TripMode? {
        switch state {
        case .unknown:       return previous
        case .home:          return nil
        case .away(let a):   return tripMode(from: a, trips: trips)
        }
    }

    static func publish(items: [HorizonWidgetSnapshot.Item], tripMode: HorizonWidgetSnapshot.TripMode? = nil) {
        write(HorizonWidgetSnapshot(state: .ready, items: items, writtenAt: Date(), tripMode: tripMode))
    }

    static func clear() {
        write(.signedOut())
    }

    private static func write(_ snapshot: HorizonWidgetSnapshot) {
        #if !targetEnvironment(macCatalyst)
        guard HorizonWidgetSnapshot.write(snapshot) else { return }
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: HorizonWidgetSnapshot.widgetKind)
        #endif
        #endif
    }
}
