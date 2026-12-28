import Foundation
import Observation
import Supabase

/// A trip on the packing-only screen (`fam_horizon_my_packing_trips`): no budget, notes or bookings.
struct MyPackingTrip: Decodable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var departDate: Date?
    var returnDate: Date?
    var coverPhotoURL: String?
    var coverFocusX = 0.5
    var coverFocusY = 0.5
    var mineTotal: Int
    var minePacked: Int

    enum CodingKeys: String, CodingKey {
        case id, name
        case departDate = "depart_date"
        case returnDate = "return_date"
        case coverPhotoURL = "cover_photo_url"
        case coverFocusX = "cover_focus_x"
        case coverFocusY = "cover_focus_y"
        case mineTotal = "mine_total"
        case minePacked = "mine_packed"
    }
}

extension MyPackingTrip {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        departDate = try decodeDateOnlyIfPresent(c, forKey: .departDate)
        returnDate = try decodeDateOnlyIfPresent(c, forKey: .returnDate)
        coverPhotoURL = try c.decodeIfPresent(String.self, forKey: .coverPhotoURL)
        coverFocusX = try c.decodeIfPresent(Double.self, forKey: .coverFocusX) ?? 0.5
        coverFocusY = try c.decodeIfPresent(Double.self, forKey: .coverFocusY) ?? 0.5
        mineTotal = try c.decode(Int.self, forKey: .mineTotal)
        minePacked = try c.decode(Int.self, forKey: .minePacked)
    }
}

/// One item as a family member sees it (`fam_horizon_my_packing`). Only `isMine` rows can be ticked.
struct MyPackingItem: Decodable, Identifiable, Hashable {
    let id: UUID
    var item: String
    var category: String?
    var icon: String?
    var quantity: Int
    var memberID: UUID?
    var memberName: String?
    var memberAvatar: String?
    var checked: Bool
    var isMine: Bool

    enum CodingKeys: String, CodingKey {
        case id, item, category, icon, quantity, checked
        case memberID = "member_id"
        case memberName = "member_name"
        case memberAvatar = "member_avatar"
        case isMine = "is_mine"
    }
}

/// The packing-only screen's sections: Yours, Shared, then each other person by name.
struct MyPackingSection: Identifiable, Equatable {
    enum Kind: Equatable { case mine, shared, person(name: String, avatarURL: String?) }
    let id: String
    let kind: Kind
    let items: [MyPackingItem]

    static func build(_ items: [MyPackingItem]) -> [MyPackingSection] {
        func sorted(_ rows: [MyPackingItem]) -> [MyPackingItem] {
            rows.sorted { $0.item.localizedCaseInsensitiveCompare($1.item) == .orderedAscending }
        }
        var out: [MyPackingSection] = []
        let mine = items.filter(\.isMine)
        if !mine.isEmpty { out.append(MyPackingSection(id: "mine", kind: .mine, items: sorted(mine))) }
        let shared = items.filter { !$0.isMine && $0.memberID == nil }
        if !shared.isEmpty { out.append(MyPackingSection(id: "shared", kind: .shared, items: sorted(shared))) }
        let others = Dictionary(grouping: items.filter { !$0.isMine && $0.memberID != nil }, by: \.memberID)
        out += others.compactMap { id, rows in
            guard let id, let first = rows.first else { return nil }
            return MyPackingSection(id: id.uuidString,
                                    kind: .person(name: first.memberName ?? "Someone", avatarURL: first.memberAvatar),
                                    items: sorted(rows))
        }
        .sorted { a, b in
            guard case .person(let x, _) = a.kind, case .person(let y, _) = b.kind else { return false }
            let order = x.localizedCaseInsensitiveCompare(y)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        return out
    }
}

/// A family member's own packing (a child's whole app): reads and ticks through three server functions
/// that only ever return trips they are on and only ever change their own rows. The packing table
/// itself refuses them.
@Observable
@MainActor
final class MyPackingStore {
    private(set) var trips: [MyPackingTrip] = []
    private(set) var itemsByTrip: [UUID: [MyPackingItem]] = [:]
    private(set) var hasLoaded = false
    /// The last read failed. Whatever was on screen stays.
    private(set) var failure: String?
    /// Ticks on their way to the server, shown at once.
    private(set) var pending: [UUID: Bool] = [:]

    @ObservationIgnored private let tripsFlight = LoadFlight("load.myPacking.trips")
    @ObservationIgnored private var itemFlights: [UUID: LoadFlight] = [:]
    /// Bumped when a tick starts and when it ends, so rows read around one are read again.
    @ObservationIgnored private var ticks = 0

    private static let loadError = "Couldn't load your packing list. Check your connection and try again."

    private struct TripParams: Encodable { let p_trip: UUID }
    private struct TickParams: Encodable { let p_id: UUID; let p_checked: Bool }

    private var isDemo: Bool {
        #if DEBUG
        DemoMode.isActive
        #else
        false
        #endif
    }

    func loadTrips(joining: Bool = true) async {
        guard !isDemo else { return }
        try? await tripsFlight.run(joining: joining) { [weak self] in await self?.fetchTrips() }
    }

    private func fetchTrips() async {
        let epoch = LoadEpoch.current
        do {
            let rows: [MyPackingTrip] = try await settled {
                try await supabase.rpc("fam_horizon_my_packing_trips").execute().value
            }
            guard LoadFlight.isCurrent(epoch) else { return }
            trips = rows
            hasLoaded = true
            failure = nil
        } catch {
            guard LoadFlight.isCurrent(epoch), !ActionErrors.isCancellation(error) else { return }
            failure = Self.loadError
        }
    }

    func loadItems(_ tripID: UUID, joining: Bool = true) async {
        guard !isDemo else { return }
        let flight = itemFlights[tripID] ?? LoadFlight("load.myPacking.items")
        itemFlights[tripID] = flight
        try? await flight.run(joining: joining) { [weak self] in await self?.fetchItems(tripID) }
    }

    private func fetchItems(_ tripID: UUID) async {
        let epoch = LoadEpoch.current
        do {
            let rows: [MyPackingItem] = try await settled {
                try await supabase.rpc("fam_horizon_my_packing", params: TripParams(p_trip: tripID)).execute().value
            }
            guard LoadFlight.isCurrent(epoch) else { return }
            itemsByTrip[tripID] = rows.map { row in
                var row = row
                if let checked = pending[row.id] { row.checked = checked }
                return row
            }
            count(tripID)
            failure = nil
        } catch {
            guard LoadFlight.isCurrent(epoch), !ActionErrors.isCancellation(error) else { return }
            failure = Self.loadError
        }
    }

    /// Reads again (twice at most) when a tick started or finished meanwhile: the answer may be from
    /// before it.
    private func settled<T>(_ fetch: () async throws -> T) async throws -> T {
        var before = ticks
        var rows = try await fetch()
        for _ in 0..<2 where before != ticks {
            before = ticks
            rows = try await fetch()
        }
        return rows
    }

    /// Ticks or unticks one of their own items: shown at once, put back if the server refuses.
    func toggle(_ item: MyPackingItem, in tripID: UUID) async {
        guard item.isMine, pending[item.id] == nil else { return }
        let checked = !item.checked
        set(item.id, checked, in: tripID)
        guard !isDemo else { return }
        let epoch = LoadEpoch.current
        pending[item.id] = checked
        ticks += 1
        do {
            try await supabase.rpc("fam_horizon_packing_tick", params: TickParams(p_id: item.id, p_checked: checked)).execute()
            guard LoadFlight.isCurrent(epoch) else { return }
        } catch {
            guard LoadFlight.isCurrent(epoch) else { return }
            set(item.id, !checked, in: tripID)
            ActionErrors.shared.report(checked ? "tick \(item.item)" : "untick \(item.item)", PackingWrites.readable(error))
        }
        pending[item.id] = nil
        ticks += 1
    }

    private func set(_ id: UUID, _ checked: Bool, in tripID: UUID) {
        guard let i = itemsByTrip[tripID]?.firstIndex(where: { $0.id == id }) else { return }
        itemsByTrip[tripID]?[i].checked = checked
        count(tripID)
    }

    /// The trip card follows the list.
    private func count(_ tripID: UUID) {
        guard let i = trips.firstIndex(where: { $0.id == tripID }), let mine = itemsByTrip[tripID]?.filter(\.isMine) else { return }
        trips[i].mineTotal = mine.count
        trips[i].minePacked = mine.filter(\.checked).count
    }

    /// Sign-out or a different account: nothing of the old account survives.
    func resetForAccountChange() {
        tripsFlight.cancel()
        itemFlights.values.forEach { $0.cancel() }
        itemFlights = [:]
        trips = []; itemsByTrip = [:]; pending = [:]
        hasLoaded = false; failure = nil
    }

    #if DEBUG
    /// Demo mode only (`DemoMode`), and tests.
    func replaceForDemo(_ rows: [MyPackingTrip], items: [UUID: [MyPackingItem]]) {
        trips = rows; itemsByTrip = items; hasLoaded = true
        rows.forEach { count($0.id) }
    }
    #endif
}
