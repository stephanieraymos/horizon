import Foundation
import Observation
import Supabase

/// What Trip Mode knows beyond the trips themselves (horizon#22): the signed-in member's own early
/// start / early end per trip (`fam_trip_mode_overrides`) and the family's attendee rows, which
/// say who is going on a trip and who declined. The rule itself is `TripModeRule`.
///
/// Loads like the other stores: single-flight, publishes only on success and only for the account
/// that asked. A load that fails changes nothing, so a store that never loaded stays `unknown`
/// and one that did keeps its last good answer; nothing here ever answers "home" for lack of data.
///
/// Privacy: the state is for this member's own screens (Home, the trip's card, the widget) only.
/// Nothing here may reach notifications, Spotlight or App Intents.
@Observable
@MainActor
final class TripModeStore {
    private(set) var overrides: [TripModeOverrideRow] = []
    private(set) var attendees: [TripAttendee] = []
    /// Overrides and attendees have both loaded for this account.
    private(set) var hasLoaded = false

    @ObservationIgnored private(set) var lastLoadFailure: Error?
    @ObservationIgnored private let flight = LoadFlight("load.tripmode")
    @ObservationIgnored private var freshness = LoadFreshness()

    // MARK: State

    /// The state today, from the loaded trips and this member. `unknown` until trips, family and this
    /// store have all loaded.
    func state(trips: TripsStore, family: FamilyStore, today: String = TripModeDay.key(for: Date())) -> TripModeState {
        let ready = hasLoaded && trips.hasLoaded && family.hasLoaded && family.currentMember != nil
        guard ready, let me = family.currentMember else { return .unknown }
        return TripModeRule.state(today: today, loaded: true,
                                  candidates: candidates(trips.trips, me: me),
                                  overrides: overrides.map(\.days))
    }

    func candidates(_ trips: [Trip], me: FamilyMember) -> [TripModeCandidate] {
        trips.map { candidate($0, me: me) }
    }

    func candidate(_ trip: Trip, me: FamilyMember) -> TripModeCandidate {
        TripModeCandidate(
            id: trip.id.uuidString,
            startDay: trip.departDate.map { dateOnlyString(from: $0) },
            endDay: trip.returnDate.map { dateOnlyString(from: $0) },
            isTrip: trip.kind == .trip,
            isArchived: trip.archived,
            isTraveller: Self.isTraveller(trip: trip, me: me, attendees: attendees))
    }

    func override(for tripID: UUID) -> TripModeOverrideRow? {
        overrides.first { $0.tripID == tripID }
    }

    /// Whether the member is on the trip: no declined attendee row for them, AND (their name is in
    /// `travelers`, ignoring case and surrounding space, OR they have a non-declined attendee row).
    /// The same test Carousel uses for "traveller", plus "declined means not away".
    static func isTraveller(trip: Trip, me: FamilyMember, attendees: [TripAttendee]) -> Bool {
        let mine = attendees.filter { $0.tripID == trip.id && isMe($0, me) }
        if mine.contains(where: { $0.status == .declined }) { return false }
        if !mine.isEmpty { return true }
        let name = normalized(me.name)
        guard !name.isEmpty else { return false }
        return (trip.travelers ?? []).contains { normalized($0) == name }
    }

    private static func isMe(_ row: TripAttendee, _ me: FamilyMember) -> Bool {
        if let id = row.memberID { return id == me.id }
        guard let n = row.name else { return false }
        let name = normalized(me.name)
        return !name.isEmpty && normalized(n) == name
    }

    private static func normalized(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: Load

    func refreshIfStale(maxAge: TimeInterval = 60) async {
        guard !freshness.isFresh(maxAge: maxAge) else { return }
        await load()
    }

    func load(joining: Bool = true) async {
        #if DEBUG
        guard !DemoMode.isActive else { return }
        #endif
        try? await flight.run(joining: joining) { [weak self] in
            await self?.performLoad()
        }
    }

    private func performLoad() async {
        let epoch = LoadEpoch.current
        guard supabase.auth.currentUser?.id != nil else { return }
        do {
            async let o: [TripModeOverrideRow] = supabase.from("fam_trip_mode_overrides").select()
                .order("trip_id").limit(TripsStore.rowLimit).execute().value
            async let a: [TripAttendee] = supabase.from("fam_trip_attendees").select()
                .order("trip_id").order("id").limit(TripsStore.rowLimit).execute().value
            let (overrideRows, attendeeRows) = try await (o, a)
            guard LoadFlight.isCurrent(epoch) else { return }
            overrides = overrideRows
            attendees = attendeeRows
            lastLoadFailure = nil
            hasLoaded = true
            freshness.markLoaded()
        } catch {
            guard LoadFlight.isCurrent(epoch), !ActionErrors.isCancellation(error) else { return }
            lastLoadFailure = error
        }
    }

    /// Sign-out or a different account: nothing of the old account's state survives.
    func resetForAccountChange() {
        flight.cancel()
        freshness.reset()
        overrides = []
        attendees = []
        hasLoaded = false
        lastLoadFailure = nil
    }

    #if DEBUG
    /// `-HorizonDemo`: mark the store loaded with no overrides, so the state comes from the SAME
    /// `TripModeRule` over the demo trips. No network. The demo member is a traveller through the
    /// demo trip's `travelers` names.
    func seedForDemo() {
        overrides = []
        attendees = []
        lastLoadFailure = nil
        hasLoaded = true
    }
    #endif

    // MARK: Actions (each reports its own failure; true = done)

    /// Start Trip Mode today, before the planned departure. Clears an earlier "end" for this trip.
    @discardableResult
    func startNow(_ trip: Trip, today: String = TripModeDay.key(for: Date())) async -> Bool {
        await save(trip, startsOn: today, endsOn: nil, action: "start Trip Mode")
    }

    /// End Trip Mode today: the last away day becomes yesterday. Keeps an early start.
    @discardableResult
    func endNow(_ trip: Trip, today: String = TripModeDay.key(for: Date())) async -> Bool {
        guard let yesterday = TripModeDay.adding(-1, to: today) else { return false }
        // Carry the CURRENT early start, not a copy that may be out of date.
        await load(joining: false)
        return await save(trip, startsOn: override(for: trip.id)?.startsOn, endsOn: yesterday, action: "end Trip Mode")
    }

    /// Forget the override: the trip's own dates decide again.
    @discardableResult
    func backToTripDates(_ trip: Trip) async -> Bool {
        guard override(for: trip.id) != nil else { return true }
        #if DEBUG
        if DemoMode.isActive { overrides.removeAll { $0.tripID == trip.id }; return true }
        #endif
        let epoch = LoadEpoch.current
        do {
            // Zero deleted rows is fine here: it is already gone (another device, or never saved).
            let _: [WrittenRow] = try await supabase.from("fam_trip_mode_overrides").delete()
                .eq("trip_id", value: trip.id).select("id").execute().value
            flight.noteWrite()
            if LoadFlight.isCurrent(epoch) { overrides.removeAll { $0.tripID == trip.id } }
            await load(joining: false)
            return true
        } catch {
            ActionErrors.shared.report("go back to the trip dates", error)
            return false
        }
    }

    private func save(_ trip: Trip, startsOn: String?, endsOn: String?, action: String) async -> Bool {
        #if DEBUG
        if DemoMode.isActive {   // local state only: no session, no write
            overrides.removeAll { $0.tripID == trip.id }
            overrides.append(TripModeOverrideRow(id: UUID(), tripID: trip.id, startsOn: startsOn, endsOn: endsOn))
            return true
        }
        #endif
        guard let userID = supabase.auth.currentUser?.id else {
            ActionErrors.shared.report("Couldn't \(action). You're signed out.")
            return false
        }
        let epoch = LoadEpoch.current
        let row = TripModeOverrideWrite(userID: userID, tripID: trip.id, startsOn: startsOn, endsOn: endsOn)
        do {
            // Refused by RLS = 2xx with no rows, which must not look saved.
            let rows: [WrittenRow] = try await supabase.from("fam_trip_mode_overrides")
                .upsert(row, onConflict: "user_id,trip_id").select("id").execute().value
            try WrittenRows.require(rows)
            flight.noteWrite()
            // A sign-out or account switch during the write: touch nothing of the new account's state.
            if LoadFlight.isCurrent(epoch) {
                overrides.removeAll { $0.tripID == trip.id }
                overrides.append(TripModeOverrideRow(id: rows[0].id, tripID: trip.id, startsOn: startsOn, endsOn: endsOn))
            }
            await load(joining: false)
            return true
        } catch {
            ActionErrors.shared.report(action, error)
            return false
        }
    }
}

/// A row of `fam_trip_mode_overrides` as read.
struct TripModeOverrideRow: Decodable, Identifiable, Equatable {
    let id: UUID
    let tripID: UUID
    let startsOn: String?
    let endsOn: String?

    var days: TripModeOverrideDays {
        TripModeOverrideDays(tripID: tripID.uuidString, startsOn: startsOn, endsOn: endsOn)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case tripID = "trip_id"
        case startsOn = "starts_on"
        case endsOn = "ends_on"
    }
}

/// An upsert body. A cleared side is an EXPLICIT null: an omitted key would leave the old value in
/// place on conflict, so "start now" could never clear an earlier "end".
struct TripModeOverrideWrite: Encodable, Equatable {
    let userID: UUID
    let tripID: UUID
    let startsOn: String?
    let endsOn: String?

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case tripID = "trip_id"
        case startsOn = "starts_on"
        case endsOn = "ends_on"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(userID, forKey: .userID)
        try c.encode(tripID, forKey: .tripID)
        if let startsOn { try c.encode(startsOn, forKey: .startsOn) } else { try c.encodeNil(forKey: .startsOn) }
        if let endsOn { try c.encode(endsOn, forKey: .endsOn) } else { try c.encodeNil(forKey: .endsOn) }
    }
}
