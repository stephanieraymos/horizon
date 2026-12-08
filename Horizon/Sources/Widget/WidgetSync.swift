import Foundation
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
            case .birthday:
                // Synthesized from People: no row for a deep link to open.
                link = nil
                endDay = nil
            }
            return HorizonWidgetSnapshot.Item(
                id: c.id, title: c.title,
                day: HorizonWidgetSnapshot.dayString(c.date, calendar: calendar),
                endDay: endDay, badge: c.badge, systemImage: c.systemImage, link: link)
        }
    }

    static func publish(items: [HorizonWidgetSnapshot.Item]) {
        write(HorizonWidgetSnapshot(state: .ready, items: items, writtenAt: Date()))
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
