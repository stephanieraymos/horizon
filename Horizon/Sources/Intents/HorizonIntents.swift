import AppIntents
import Foundation

// App Intents for Siri, Shortcuts and Spotlight (horizon#6). Every write asks
// for confirmation first and goes through `TripDetailStore`, exactly like Quick
// Add; every failure is thrown so Siri says it rather than claiming success.

enum TripListKind: String, AppEnum {
    case todo, packing

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "List")
    static let caseDisplayRepresentations: [TripListKind: DisplayRepresentation] = [
        .todo: "To-dos",
        .packing: "Packing",
    ]
}

struct AddToTripIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to a Trip"
    static let description = IntentDescription("Adds a to-do or a packing item to one of your trips.")
    /// A write: never from a locked phone.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @MainActor static var recentAdds = IntentLogic.RecentAdds()

    @Parameter(title: "Item", requestValueDialog: "What should I add?")
    var text: String

    @Parameter(title: "Trip", requestValueDialog: "Which trip?")
    var trip: TripEntity

    @Parameter(title: "List", default: .todo)
    var list: TripListKind

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to \(\.$trip)'s \(\.$list)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let item: String
        switch IntentLogic.checkCapture(text) {
        case .ok(let line): item = line
        case .empty:        throw HorizonIntentError.emptyItem
        case .tooLong:      throw HorizonIntentError.itemTooLong
        }
        let trips = try await IntentStores.loadedTrips()
        guard let target = trips.first(where: { $0.id == trip.id }) else { throw HorizonIntentError.tripNotFound }
        let listName = list == .todo ? "to-dos" : "packing list"

        try await requestConfirmation(
            result: .result(dialog: "Add “\(item)” to \(target.name)'s \(listName)?"),
            confirmationActionName: .add)

        let key = IntentLogic.RecentAdds.key(tripID: target.id, list: list.rawValue, title: item)
        guard Self.recentAdds.reserve(key, now: Date()) else {
            return .result(dialog: "“\(item)” was already added to \(target.name) a moment ago.")
        }
        let store = TripDetailStore(tripID: target.id)
        store.reportsFailures = false   // thrown below, so Siri says it; no in-app alert too
        let saved: Bool
        switch list {
        case .todo:
            await store.load(joining: false)   // for `sort`: new to-dos go last, as in Quick Add
            saved = await store.saveTodo(TripTodo(tripID: target.id, familyID: target.familyID, title: item,
                                                  sort: store.todos.count,
                                                  createdBy: IntentStores.family?.currentMember?.userID))
        case .packing:
            saved = await store.savePacking(PackingItem(tripID: target.id, memberID: nil, item: item))
        }
        guard saved else {
            Self.recentAdds.release(key)
            throw HorizonIntentError.saveFailed
        }
        return .result(dialog: "Added “\(item)” to \(target.name).")
    }
}

struct NextTripIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Trip"
    static let description = IntentDescription("Tells you how long until your next trip.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<TripEntity?> {
        let trips = try await IntentStores.loadedTrips()
        let next = IntentLogic.nextTrip(in: trips, today: Date())
        let dialog = IntentLogic.nextTripDialog(next)
        switch next {
        case .none:
            return .result(value: nil, dialog: "\(dialog)")
        case .underway(let trip, _), .upcoming(let trip, _):
            return .result(value: TripEntityQuery.entity(trip), dialog: "\(dialog)")
        }
    }
}

struct TripWeatherIntent: AppIntent {
    static let title: LocalizedStringResource = "Trip Weather"
    static let description = IntentDescription("Gets the forecast for a trip's destination from Open-Meteo.")

    @Parameter(title: "Trip", requestValueDialog: "Which trip?")
    var trip: TripEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Weather for \(\.$trip)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trips = try await IntentStores.loadedTrips()
        guard let target = trips.first(where: { $0.id == trip.id }) else { throw HorizonIntentError.tripNotFound }
        let placeName = IntentStores.trips?.destination(for: target)?.name ?? target.destination?.nilIfBlank
        guard let placeName else {
            return .result(dialog: "\(target.name) has no destination, so there's no forecast.")
        }
        switch IntentLogic.weatherWindow(depart: target.departDate, ret: target.returnDate, today: Date()) {
        case .noDates:
            return .result(dialog: "\(target.name) has no dates yet, so there's no forecast.")
        case .past:
            return .result(dialog: "\(target.name) is over.")
        case .tooFar(let wait):
            return .result(dialog: "\(target.name) is too far off for a forecast. Check back in \(wait) days.")
        case .forecast(let start, let end):
            guard let geo = await WeatherService.geocode(placeName) else {
                return .result(dialog: "Horizon couldn't find \(placeName) on the map.")
            }
            let days = await WeatherService.dailyForecast(latitude: geo.latitude, longitude: geo.longitude,
                                                          start: start, end: end)
            guard !days.isEmpty else {
                return .result(dialog: "Horizon couldn't get the forecast right now. Try again later.")
            }
            return .result(dialog: "\(IntentLogic.weatherDialog(place: placeName, days: days))")
        }
    }
}

/// Opens a trip, from Spotlight or Shortcuts.
struct OpenTripIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Trip"

    @Parameter(title: "Trip")
    var target: TripEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentStores.deepLink?.pendingTripID = target.id
        return .result()
    }
}

struct HorizonShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextTripIntent(), phrases: [
            "Next trip in \(.applicationName)",
            "When is my next trip in \(.applicationName)",
        ], shortTitle: "Next Trip", systemImageName: "airplane.departure")
        AppShortcut(intent: AddToTripIntent(), phrases: [
            "Add to a trip in \(.applicationName)",
            "Add to \(\.$trip) in \(.applicationName)",
        ], shortTitle: "Add to Trip", systemImageName: "plus.circle")
        AppShortcut(intent: TripWeatherIntent(), phrases: [
            "Trip weather in \(.applicationName)",
            "Weather for \(\.$trip) in \(.applicationName)",
        ], shortTitle: "Trip Weather", systemImageName: "cloud.sun")
        AppShortcut(intent: OpenTripIntent(), phrases: [
            "Open \(\.$target) in \(.applicationName)",
        ], shortTitle: "Open Trip", systemImageName: "suitcase")
    }
}
