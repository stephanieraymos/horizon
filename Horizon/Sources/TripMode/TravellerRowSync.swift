import Foundation

/// Keeps `fam_trip_attendees` in step with a trip's traveller list (horizon#36). Pure: no network.
///
/// The traveller rule is the server's and AppShellKit's `TripModeTraveller`: any `declined` row for a
/// person means not away; otherwise a non-declined row OR their name in `travelers` (trimmed,
/// case-insensitive) means away. A row belongs to a name when its `member_id` is the member that name
/// resolves to, or it has no `member_id` and the trimmed, lowercased names match.
enum TravellerRowSync {
    struct Plan: Equatable {
        /// Rows to delete (removed travellers, and on party to trip the guests who were not picked).
        var deletes: [UUID] = []
        /// Declined rows that become `going` (she added the person back).
        var toGoing: [UUID] = []
        /// Roster members to insert as `going` (always with `member_id`; never a name-only row).
        var inserts: [UUID] = []

        var isEmpty: Bool { deletes.isEmpty && toGoing.isEmpty && inserts.isEmpty }
    }

    static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The names with no repeats (by key) and no blanks, in order.
    private static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { n in
            let k = key(n)
            return !k.isEmpty && seen.insert(k).inserted
        }
    }

    /// A stale editor must not undo what someone else saved: the FRESH server list, minus the names she
    /// removed, plus the names she added (appended), keeping the server's order.
    static func mergedTravellers(server: [String], original: [String], new: [String]) -> [String] {
        let originalKeys = Set(original.map(key)), newKeys = Set(new.map(key))
        let removed = originalKeys.subtracting(newKeys)
        var result = unique(server).filter { !removed.contains(key($0)) }
        var have = Set(result.map(key))
        for name in unique(new) where !originalKeys.contains(key(name)) && have.insert(key(name)).inserted {
            result.append(name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result
    }

    /// Whether `row` is this name's row. An unresolved name matches only name-only rows.
    static func matches(_ row: TripAttendee, name: String, memberID: UUID?) -> Bool {
        if let rowMember = row.memberID { return rowMember == memberID }
        guard let rowName = row.name else { return false }
        return key(rowName) == key(name)
    }

    /// What to write so the rows agree with the change from `original` to `new`. Only names she added or
    /// removed are touched, so an unchanged person's rows (a declined one included) are left alone.
    /// `resolve` maps a name to its roster member id, or nil when there is none or more than one.
    /// `new` is HER list, so only her own additions and removals are planned; what someone else changed
    /// on the server is never applied to rows as if she had.
    /// `partyToTrip`: the plan was not a trip and now is, so every non-declined row whose person is not
    /// in `keeping` (default `new`; the editor passes the merged list) goes too (a guest list is not a
    /// traveller list).
    static func plan(original: [String], new: [String], rows: [TripAttendee], partyToTrip: Bool = false,
                     keeping: [String]? = nil,
                     resolve: (String) -> UUID?) -> Plan {
        let originalKeys = Set(original.map(key)), newKeys = Set(new.map(key))
        var plan = Plan()
        var deleting = Set<UUID>(), going = Set<UUID>(), inserting = Set<UUID>()

        for name in unique(original) where !newKeys.contains(key(name)) {
            let member = resolve(name)
            for row in rows where matches(row, name: name, memberID: member) {
                if deleting.insert(row.id).inserted { plan.deletes.append(row.id) }
            }
        }
        for name in unique(new) where !originalKeys.contains(key(name)) {
            let member = resolve(name)
            let mine = rows.filter { matches($0, name: name, memberID: member) }
            if mine.contains(where: { $0.status != .declined }) { continue }
            let declined = mine.filter { $0.status == .declined }
            if !declined.isEmpty {
                for row in declined where going.insert(row.id).inserted { plan.toGoing.append(row.id) }
            } else if let member, inserting.insert(member).inserted {
                plan.inserts.append(member)
            }
        }
        if partyToTrip {
            let names = unique(keeping ?? new).map { ($0, resolve($0)) }
            for row in rows where row.status != .declined {
                if names.contains(where: { matches(row, name: $0.0, memberID: $0.1) }) { continue }
                if deleting.insert(row.id).inserted { plan.deletes.append(row.id) }
            }
        }
        // A row cannot be both deleted and flipped.
        plan.toGoing.removeAll { deleting.contains($0) }
        return plan
    }
}
