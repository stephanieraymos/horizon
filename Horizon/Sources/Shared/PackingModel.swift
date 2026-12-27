import Foundation

/// T5: the pure rules behind the Packing and to-dos tab (grouping order, counts, scope, the
/// template offer) so they can be tested without a view. No `Date` comparison with `>=`/`<=`.
enum PackingModel {
    static let everyone = "Everyone"
    static let other = "Other"

    /// "Other" and "Everyone" are catch-alls and always sort last.
    static func isCatchAll(_ title: String) -> Bool { title == other || title == everyone }

    /// Alphabetical, catch-all buckets last. Used for every packing group list.
    static func groupBefore(_ a: String, _ b: String) -> Bool {
        if isCatchAll(a) != isCatchAll(b) { return !isCatchAll(a) }
        return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
    }

    struct Counts: Equatable {
        let packed: Int
        let total: Int
        var fraction: Double { total == 0 ? 0 : Double(packed) / Double(total) }
        var isComplete: Bool { total > 0 && packed == total }
    }

    static func counts(_ items: [PackingItem]) -> Counts {
        Counts(packed: items.filter(\.checked).count, total: items.count)
    }

    /// Whose list the tab shows.
    enum Scope: Hashable {
        case all
        case everyone
        case person(UUID)
    }

    static func matches(_ item: PackingItem, scope: Scope) -> Bool {
        switch scope {
        case .all: true
        case .everyone: item.memberID == nil
        case .person(let id): item.memberID == id
        }
    }

    /// The chips: All, each traveller who has items (by name), then Everyone last if anything is shared.
    static func scopes(items: [PackingItem], travelers: [(id: UUID, name: String)]) -> [Scope] {
        let owners = Set(items.compactMap(\.memberID))
        var out: [Scope] = [.all]
        out += travelers.filter { owners.contains($0.id) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { .person($0.id) }
        if items.contains(where: { $0.memberID == nil }) { out.append(.everyone) }
        return out
    }

    /// The trip's travellers among the family (fallback: the whole family).
    static func travelers(of trip: Trip, among members: [FamilyMember]) -> [FamilyMember] {
        let names = Set((trip.travelers ?? []).map { $0.lowercased() })
        let onTrip = members.filter { names.contains($0.name.lowercased()) }
        return onTrip.isEmpty ? members : onTrip
    }

    struct TabGroup: Equatable {
        let title: String
        let items: [PackingItem]
    }

    struct TabRows: Equatable {
        let groups: [TabGroup]
        /// Unpacked items not shown because of the cap.
        let hidden: Int
    }

    /// Unpacked rows for the tab, grouped by person (catch-all last), at most `limit` rows shown.
    static func tabRows(items: [PackingItem], scope: Scope, name: (UUID) -> String?, limit: Int) -> TabRows {
        let open = items.filter { !$0.checked && matches($0, scope: scope) }
        let grouped = Dictionary(grouping: open) { item in item.memberID.flatMap(name) ?? everyone }
        var left = max(0, limit)
        var groups: [TabGroup] = []
        for title in grouped.keys.sorted(by: groupBefore) {
            let sorted = (grouped[title] ?? []).sorted { $0.item.localizedCaseInsensitiveCompare($1.item) == .orderedAscending }
            let shown = Array(sorted.prefix(left))
            left -= shown.count
            if !shown.isEmpty { groups.append(TabGroup(title: title, items: shown)) }
        }
        return TabRows(groups: groups, hidden: open.count - groups.reduce(0) { $0 + $1.items.count })
    }

    /// "Save this list as a template?" once everything is packed, unless she said not now on this device.
    static func offersTemplate(_ counts: Counts, dismissed: Bool) -> Bool {
        counts.isComplete && !dismissed
    }
}

/// To-do ordering and the overdue rule (civil days, not instants).
enum TodoModel {
    /// Undone first, each block by due date ascending (undated last), then title.
    static func sorted(_ todos: [TripTodo]) -> [TripTodo] {
        todos.sorted { a, b in
            if a.done != b.done { return !a.done }
            let da = a.dueDate ?? .distantFuture
            let db = b.dueDate ?? .distantFuture
            if da != db { return da < db }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
    }

    static func isOverdue(due: Date?, done: Bool, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let due, !done else { return false }
        return calendar.startOfDay(for: due) < calendar.startOfDay(for: now)
    }
}

/// An editor's Save: show the spinner, run the write, and bring Save back if it failed
/// (the stuck-spinner bug, T-89). On success the caller dismisses.
enum SaveFlow {
    @MainActor
    static func run(setSaving: (Bool) -> Void, _ write: () async -> Bool) async -> Bool {
        setSaving(true)
        let ok = await write()
        if !ok { setSaving(false) }
        return ok
    }
}
