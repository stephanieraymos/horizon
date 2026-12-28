import AppIntents
import CoreSpotlight
import Foundation
import SupabaseSessionKit

/// The app's own stores, reachable from App Intents (horizon#6). Intents run in
/// the app process, so they read and write through the same `TripsStore` /
/// `FamilyStore` the UI shows, never a second Supabase path. Set once in
/// `HorizonApp.init`.
@MainActor
enum IntentStores {
    static var auth: AuthSession?
    static var storedSession: StoredSessionWatch?
    static var trips: TripsStore?
    static var family: FamilyStore?
    static var deepLink: DeepLinkRouter?

    /// Loaded trips, refreshing a stale or never-loaded store first. Mirrors
    /// RootView's launch: wait for the stored session, validate it, load, and
    /// recover once from a 42501. Throws `.signedOut` only for no or a dead
    /// session; offline (including a stored session the launch could not
    /// refresh) or a failed family/trips load is `.loadFailed`. Somebody who isn't
    /// an admin gets `.notAllowed` before any trip is read.
    static func loadedTrips() async throws -> [Trip] {
        guard let auth, let storedSession, let trips, let family else { throw HorizonIntentError.notReady }
        let resolved = await storedSession.waitUntilResolved()
        var check: SessionCheck?
        if resolved && auth.isSignedIn { check = await auth.validate() }
        switch IntentLogic.sessionGate(resolved: resolved, sessionUnavailable: storedSession.storedSessionUnavailable,
                                       signedIn: auth.isSignedIn, sessionDead: check == .dead) {
        case .notReady:    throw HorizonIntentError.notReady
        case .signedOut:   throw HorizonIntentError.signedOut
        case .unavailable: throw HorizonIntentError.loadFailed
        case .proceed:   break
        }
        await family.refreshIfStale()
        if let failure = family.lastLoadFailure, SessionRules.isPermissionDenied(failure),
           await auth.recoverFromPermissionDenied(failure) {
            await family.load(joining: false)
        }
        switch HorizonAccess.decide(userID: auth.userID, member: family.currentMember,
                                    cached: AccessCache.role(for: auth.userID)) {
        case .full:    break
        case .limited: throw HorizonIntentError.notAllowed
        case .unknown: throw HorizonIntentError.loadFailed
        }
        await trips.refreshIfStale()
        if let failure = trips.lastLoadFailure, SessionRules.isPermissionDenied(failure),
           await auth.recoverFromPermissionDenied(failure) {
            await trips.load(joining: false)
        }
        guard IntentLogic.dataLoaded(hasFamily: family.familyID != nil, tripsLoaded: trips.hasLoaded) else {
            throw HorizonIntentError.loadFailed
        }
        return trips.trips
    }
}

enum HorizonIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notReady, signedOut, loadFailed, tripNotFound, emptyItem, itemTooLong, saveFailed, notAllowed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady:     return "Horizon is still starting. Try again in a moment."
        case .signedOut:    return "Open Horizon and sign in first."
        case .loadFailed:   return "Horizon couldn't load your trips. Check your connection and try again."
        case .tripNotFound: return "That trip isn't in Horizon any more."
        case .emptyItem:    return "There was nothing to add."
        case .itemTooLong:  return "That's too long for one item. Use Quick Add in Horizon for longer notes."
        case .saveFailed:   return "Horizon couldn't save it. Nothing was added."
        case .notAllowed:   return "Ask a parent to do this in Horizon."
        }
    }
}

// MARK: - Trip

struct TripEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Trip")
    static let defaultQuery = TripEntityQuery()

    let id: UUID
    let name: String
    let subtitle: String?

    init(trip: Trip, destinationName: String? = nil) {
        id = trip.id
        name = trip.name
        let parts = [destinationName ?? trip.destination?.nilIfBlank,
                     IntentLogic.dateLine(depart: trip.departDate, ret: trip.returnDate)]
        let line = parts.compactMap { $0 }.joined(separator: " · ")
        subtitle = line.isEmpty ? nil : line
    }

    var displayRepresentation: DisplayRepresentation {
        if let subtitle {
            return DisplayRepresentation(title: "\(name)", subtitle: "\(subtitle)",
                                         image: .init(systemName: "airplane"))
        }
        return DisplayRepresentation(title: "\(name)", image: .init(systemName: "airplane"))
    }
}

struct TripEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [TripEntity] {
        let trips = try await IntentStores.loadedTrips()
        let wanted = Set(identifiers)
        return trips.filter { wanted.contains($0.id) }.map(Self.entity)
    }

    @MainActor
    func suggestedEntities() async throws -> [TripEntity] {
        let trips = try await IntentStores.loadedTrips()
        return IntentLogic.suggestedTrips(trips, today: Date()).map(Self.entity)
    }

    @MainActor
    func entities(matching string: String) async throws -> [TripEntity] {
        let trips = try await IntentStores.loadedTrips()
        return IntentLogic.matchingTrips(trips, text: string, today: Date()).map(Self.entity)
    }

    @MainActor
    static func entity(_ trip: Trip) -> TripEntity {
        TripEntity(trip: trip, destinationName: IntentStores.trips?.destination(for: trip)?.name)
    }
}

// MARK: - Place

struct PlaceEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Place")
    static let defaultQuery = PlaceEntityQuery()

    let id: UUID
    let name: String
    let detail: String?

    init(place: Place) {
        id = place.id
        name = place.name
        let parts = [place.category?.nilIfBlank, place.address?.nilIfBlank].compactMap { $0 }
        detail = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var displayRepresentation: DisplayRepresentation {
        if let detail {
            return DisplayRepresentation(title: "\(name)", subtitle: "\(detail)",
                                         image: .init(systemName: "mappin.circle"))
        }
        return DisplayRepresentation(title: "\(name)", image: .init(systemName: "mappin.circle"))
    }
}

struct PlaceEntityQuery: EntityStringQuery {
    @MainActor
    private func places() async throws -> [Place] {
        _ = try await IntentStores.loadedTrips()   // places load with trips
        return IntentStores.trips?.places ?? []
    }

    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [PlaceEntity] {
        let wanted = Set(identifiers)
        return try await places().filter { wanted.contains($0.id) }.map(PlaceEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [PlaceEntity] {
        Array(try await places().prefix(IntentLogic.suggestionLimit)).map(PlaceEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlaceEntity] {
        let q = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = try await places()
        let hits = q.isEmpty ? all : all.filter {
            $0.name.localizedCaseInsensitiveContains(q) || ($0.address?.localizedCaseInsensitiveContains(q) ?? false)
        }
        return Array(hits.prefix(IntentLogic.suggestionLimit)).map(PlaceEntity.init)
    }
}

// MARK: - Spotlight

/// Puts trips and places in Spotlight through the App Intents entities, and
/// takes them out again on sign-out / account change (`RootView.resetForAccountChange`).
@MainActor
enum SpotlightIndex {
    private static var lastSignature: Int?
    /// Index and clear run one after another, so a sign-out's clear can never
    /// be overtaken by an index of the old account's rows that started earlier.
    private static var work: Task<Void, Never>?

    private static func enqueue(_ job: @escaping @MainActor () async -> Void) {
        let previous = work
        work = Task { @MainActor in
            await previous?.value
            await job()
        }
    }

    static func index(trips: [Trip], places: [Place], destinationName: (Trip) -> String?) {
        let tripEntities = IntentLogic.suggestedTrips(trips, today: Date(), limit: IntentLogic.indexLimit)
            .map { TripEntity(trip: $0, destinationName: destinationName($0)) }
        let placeEntities = places.prefix(IntentLogic.indexLimit).map(PlaceEntity.init)
        var hasher = Hasher()
        for t in tripEntities { hasher.combine(t.id); hasher.combine(t.name); hasher.combine(t.subtitle) }
        for p in placeEntities { hasher.combine(p.id); hasher.combine(p.name); hasher.combine(p.detail) }
        let signature = hasher.finalize()
        guard signature != lastSignature else { return }
        lastSignature = signature
        enqueue {
            // Replace, so a deleted trip doesn't linger in Spotlight.
            let index = CSSearchableIndex.default()
            try? await index.deleteAppEntities(ofType: TripEntity.self)
            try? await index.deleteAppEntities(ofType: PlaceEntity.self)
            try? await index.indexAppEntities(tripEntities)
            try? await index.indexAppEntities(Array(placeEntities))
            HorizonShortcuts.updateAppShortcutParameters()
        }
    }

    static func clear() {
        lastSignature = nil
        enqueue {
            let index = CSSearchableIndex.default()
            try? await index.deleteAppEntities(ofType: TripEntity.self)
            try? await index.deleteAppEntities(ofType: PlaceEntity.self)
        }
    }
}
