import Foundation

/// T5: the pure rules behind the Packing and to-dos tab (grouping order, counts, scope, the
/// template offer) so they can be tested without a view. No `Date` comparison with `>=`/`<=`.
enum PackingModel {
    static let shared = "Shared"
    static let eachPerson = "Each person"
    static let onePerson = "One person"
    static let other = "Other"

    /// "Other", "Each person" and "Shared" are catch-alls and always sort last.
    static func isCatchAll(_ title: String) -> Bool { [other, eachPerson, shared].contains(title) }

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
        case shared
        case person(UUID)
    }

    static func matches(_ item: PackingItem, scope: Scope) -> Bool {
        switch scope {
        case .all: true
        case .shared: item.memberID == nil
        case .person(let id): item.memberID == id
        }
    }

    /// The chips: All, each traveller who has items (by name), then Shared last if there is any.
    static func scopes(items: [PackingItem], travelers: [(id: UUID, name: String)]) -> [Scope] {
        let owners = Set(items.compactMap(\.memberID))
        var out: [Scope] = [.all]
        out += travelers.filter { owners.contains($0.id) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { .person($0.id) }
        if items.contains(where: { $0.memberID == nil }) { out.append(.shared) }
        return out
    }

    /// The trip's travellers among the family (fallback: the whole family).
    static func travelers(of trip: Trip, among members: [FamilyMember]) -> [FamilyMember] {
        let names = Set((trip.travelers ?? []).map { $0.lowercased() })
        let onTrip = members.filter { names.contains($0.name.lowercased()) }
        return onTrip.isEmpty ? members : onTrip
    }

    /// One block of the tab: a heading (none when a single list is shown) and its lines.
    struct TabGroup: Equatable {
        let title: String?
        let lines: [PackLine]
    }

    struct TabRows: Equatable {
        let groups: [TabGroup]
        /// Lines with something left to pack that are not shown because of the cap.
        let hidden: Int
    }

    static let sharedHeading = "Shared · packed once"
    static let eachHeading = "Each person · on every list"
    static let oneHeading = "Just one person"

    /// The tab's rows: lines with something left to pack, at most `limit` of them (an Each person line
    /// counts once, however many copies it has). All shows the three kinds; one person's list shows
    /// their own copies and items, and Shared the shared ones, each as a plain list.
    static func tabRows(items: [PackingItem], scope: Scope, limit: Int) -> TabRows {
        let open = lines(items.filter { matches($0, scope: scope) })
            .filter { !$0.counts.isComplete }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let blocks: [(String?, [PackLine])]
        if scope == .all {
            blocks = [(sharedHeading, open.filter { $0.kind == .shared }), (eachHeading, open.filter { $0.kind == .each }),
                      (oneHeading, open.filter { $0.kind != .shared && $0.kind != .each })]
        } else {
            blocks = [(nil, open)]
        }
        var left = max(0, limit)
        var groups: [TabGroup] = []
        for (title, lines) in blocks {
            let shown = Array(lines.prefix(left))
            left -= shown.count
            if !shown.isEmpty { groups.append(TabGroup(title: title, lines: shown)) }
        }
        return TabRows(groups: groups, hidden: open.count - groups.reduce(0) { $0 + $1.lines.count })
    }

    // MARK: Shared / Each person / one person

    /// The travellers a line may be spread over. Unlike `travelers`, no match means nobody: falling back
    /// to the whole family would put an item on dozens of lists.
    static func strictTravelers(of trip: Trip, among members: [FamilyMember]) -> [FamilyMember] {
        let names = Set((trip.travelers ?? []).map { $0.lowercased() })
        return members.filter { names.contains($0.name.lowercased()) }
    }

    /// One thing to pack as she thinks of it: a Shared item, a line on every person's list, or one
    /// person's own item. Totals still count rows (`counts`): Shared is 1, Each person is one per copy.
    static func lines(_ items: [PackingItem]) -> [PackLine] {
        var order: [UUID] = []
        var byLine: [UUID: [PackingItem]] = [:]
        for item in items {
            let key = item.packGroup ?? item.id
            if byLine[key] == nil { order.append(key) }
            byLine[key, default: []].append(item)
        }
        return order.compactMap { key in byLine[key].flatMap { PackLine(id: key, items: $0) } }
    }

    /// Every row id of the lines these rows belong to (the rows themselves included).
    static func lineIDs(containing ids: [UUID], in items: [PackingItem]) -> Set<UUID> {
        let groups = Set(items.filter { ids.contains($0.id) }.compactMap(\.packGroup))
        return Set(ids).union(items.filter { $0.packGroup.map(groups.contains) ?? false }.map(\.id))
    }

    /// The same, in a fixed order: the ids asked for, then the line's other copies.
    static func allLineIDs(containing ids: [UUID], in items: [PackingItem]) -> [UUID] {
        let all = lineIDs(containing: ids, in: items)
        var seen = Set<UUID>()
        return (ids + items.map(\.id).filter(all.contains)).filter { seen.insert($0).inserted }
    }

    /// Where a drag or a "Move to" menu wants a row: each side is either left alone or set.
    enum Change<Value: Equatable>: Equatable {
        case keep, set(Value)
        func value(or old: Value) -> Value { if case .set(let new) = self { new } else { old } }
    }

    enum Move: Equatable {
        case none
        /// One person's copy of an Each person line can't be handed to someone else: nothing changes.
        case refused
        /// The whole line moves to the category.
        case line([UUID], category: String?)
        case row(PackingItem)
    }

    static func move(_ item: PackingItem, member: Change<UUID?>, category: Change<String?>, in items: [PackingItem]) -> Move {
        let old = item.category?.nilIfBlank
        let newMember = member.value(or: item.memberID), newCategory = category.value(or: old)
        if item.packGroup != nil {
            if newMember != item.memberID { return .refused }
            return newCategory == old ? .none : .line(allLineIDs(containing: [item.id], in: items), category: newCategory)
        }
        guard newMember != item.memberID || newCategory != old else { return .none }
        var row = item
        row.memberID = newMember
        row.category = newCategory
        return .row(row)
    }

    /// What the database does to one row: a copy that is renamed or reassigned leaves its line.
    static func detachedIfChanged(_ item: PackingItem, from old: PackingItem?) -> PackingItem {
        guard let old, old.packGroup != nil, item.item != old.item || item.memberID != old.memberID else { return item }
        var out = item
        out.packGroup = nil
        return out
    }

    /// The rows of a new line. Each person: one linked copy per member, none for an empty list.
    static func newRows(tripID: UUID, item: String, category: String?, quantity: Int,
                        for audience: PackAudience) -> [PackingItem] {
        let name = item.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return [] }
        func row(_ member: UUID?, _ group: UUID?) -> PackingItem {
            PackingItem(tripID: tripID, memberID: member, item: name, category: category?.nilIfBlank,
                        quantity: clampedQuantity(quantity), packGroup: group)
        }
        switch audience {
        case .shared: return [row(nil, nil)]
        case .one(let member): return [row(member, nil)]
        case .each:
            let group = UUID()
            return audience.members.map { row($0, group) }
        }
    }

    static func clampedQuantity(_ quantity: Int) -> Int { min(99, max(1, quantity)) }

    /// `fam_horizon_packing_set` on local rows, for demo mode (the server's answer is used otherwise).
    static func settingLine(ids: [UUID], item: String, category: String?, quantity: Int, for audience: PackAudience,
                            in items: [PackingItem], tripID: UUID) -> [PackingItem] {
        let lineIDs = lineIDs(containing: ids, in: items)
        let line = items.filter { lineIDs.contains($0.id) }
        guard let first = line.first else { return items }
        var rows = newRows(tripID: tripID, item: item, category: category, quantity: quantity, for: audience)
        guard !rows.isEmpty else { return items }
        for i in rows.indices {
            let theirs = line.filter { $0.memberID == rows[i].memberID }
            let source: [PackingItem]
            switch audience {
            case .shared: source = line
            case .one: source = theirs.isEmpty && line.count == 1 ? line : theirs
            case .each: source = theirs
            }
            let ticked = source.first(where: \.checked)
            // Keep a row's id where there is one, so the caller's ids stay good.
            let id = theirs.first?.id ?? (i == 0 && !line.contains { l in rows.contains { $0.memberID == l.memberID } } ? first.id : rows[i].id)
            rows[i] = PackingItem(id: id, tripID: tripID, memberID: rows[i].memberID, item: rows[i].item,
                                  checked: ticked != nil, category: rows[i].category, quantity: rows[i].quantity,
                                  packGroup: rows[i].packGroup, checkedBy: ticked?.checkedBy, checkedAt: ticked?.checkedAt)
        }
        return items.filter { !lineIDs.contains($0.id) } + rows
    }

    /// The rows a template adds. Shared items: one row, unless a Shared row has that name. Each person
    /// items: a copy for every member without one, joining the line that is already there.
    static func templateRows(_ template: [PackingTemplateItem], for members: [UUID], existing: [PackingItem],
                             tripID: UUID) -> [PackingItem] {
        var rows: [PackingItem] = []
        for t in template {
            let key = nameKey(t.item)
            let same = (existing + rows).filter { nameKey($0.item) == key }
            func row(_ member: UUID?, _ group: UUID?) -> PackingItem {
                PackingItem(tripID: tripID, memberID: member, item: t.item, category: t.category,
                            quantity: clampedQuantity(t.quantity), packGroup: group)
            }
            switch t.scope {
            case .shared:
                if !same.contains(where: { $0.memberID == nil }) { rows.append(row(nil, nil)) }
            case .each:
                let group = same.compactMap(\.packGroup).first ?? UUID()
                let have = Set(same.compactMap(\.memberID))
                rows += PackAudience.each(members).members.filter { !have.contains($0) }.map { row($0, group) }
            }
        }
        return rows
    }

    /// A trip's list as a template: one entry per name. It is Shared only if every row with that name is.
    static func templateItems(from packing: [PackingItem], templateID: UUID) -> [PackingTemplateItem] {
        let personal = Set(packing.filter { $0.memberID != nil }.map { nameKey($0.item) })
        var seen = Set<String>()
        var rows: [PackingTemplateItem] = []
        for p in packing where seen.insert(nameKey(p.item)).inserted {
            rows.append(PackingTemplateItem(templateID: templateID, item: p.item, category: p.category, sort: rows.count,
                                            scope: personal.contains(nameKey(p.item)) ? .each : .shared,
                                            quantity: p.quantity))
        }
        return rows
    }

    /// The list for a duplicated trip: unticked, and every line gets its own new link.
    static func duplicated(_ packing: [PackingItem], to tripID: UUID) -> [PackingItem] {
        var groups: [UUID: UUID] = [:]
        return packing.map { p in
            let group = p.packGroup.map { old -> UUID in
                let new = groups[old] ?? UUID()
                groups[old] = new
                return new
            }
            return PackingItem(tripID: tripID, memberID: p.memberID, item: p.item, checked: false,
                               autoSuggested: p.autoSuggested, category: p.category,
                               quantity: p.quantity, packGroup: group)
        }
    }

    private static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The same name typed separately for two or more owners ("Sunscreen is on 4 lists"): offered as one
    /// Shared item or one Each person line. Rows already in a line don't count.
    static func mergeCandidates(_ items: [PackingItem]) -> [MergeCandidate] {
        let loose = items.filter { $0.packGroup == nil }
        return Dictionary(grouping: loose) { nameKey($0.item) }.values
            .filter { Set($0.map(\.memberID)).count > 1 }
            .map { MergeCandidate(name: $0[0].item.trimmingCharacters(in: .whitespacesAndNewlines), items: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Travellers on none of the trip's Each person lines (they joined later), in the order given.
    static func newTravellers(items: [PackingItem], travelers: [UUID]) -> [UUID] {
        let copies = items.filter { $0.packGroup != nil }
        guard !copies.isEmpty else { return [] }
        let covered = Set(copies.compactMap(\.memberID))
        return travelers.filter { !covered.contains($0) }
    }

    /// Linked copies for one person, for every Each person line they are not on.
    static func joiningRows(_ memberID: UUID, in items: [PackingItem], tripID: UUID) -> [PackingItem] {
        lines(items).filter { $0.kind == .each && !$0.memberIDs.contains(memberID) }.map {
            PackingItem(tripID: tripID, memberID: memberID, item: $0.name, category: $0.category,
                        quantity: $0.quantity, packGroup: $0.id)
        }
    }

    /// The names on the trip that match nobody in People: they can't have a list of their own.
    static func namesWithoutPerson(of trip: Trip, among members: [FamilyMember]) -> [String] {
        let known = Set(members.map { $0.name.lowercased() })
        return (trip.travelers ?? []).filter { $0.nilIfBlank != nil && !known.contains($0.lowercased()) }
    }

    /// The child who ticked this row themselves, if one did.
    static func tickedByChild(_ item: PackingItem, members: [FamilyMember]) -> FamilyMember? {
        guard item.checked, let by = item.checkedBy else { return nil }
        return members.first { $0.id == by && $0.role == .child }
    }

    static func firstName(_ name: String) -> String { name.split(separator: " ").first.map(String.init) ?? name }

    /// What each child has ticked off themselves, newest first; children with nothing ticked are left out.
    static func childTicks(items: [PackingItem], members: [FamilyMember]) -> [ChildTicks] {
        members.filter { $0.role == .child }.compactMap { child in
            let ticked = items.filter { $0.checked && $0.checkedBy == child.id }
                .sorted { ($0.checkedAt ?? .distantPast) > ($1.checkedAt ?? .distantPast) }
            return ticked.isEmpty ? nil : ChildTicks(child: child, items: ticked)
        }
    }

    /// "Save this list as a template?" once everything is packed, unless she said not now on this device.
    static func offersTemplate(_ counts: Counts, dismissed: Bool) -> Bool {
        counts.isComplete && !dismissed
    }
}

/// Who packs an item, as chosen in an editor.
enum PackAudience: Equatable {
    /// One row for the whole group, ticked once.
    case shared
    /// A linked copy for each of these people, ticked separately.
    case each([UUID])
    case one(UUID)

    /// The value `fam_horizon_packing_set` takes.
    var scope: String {
        switch self {
        case .shared: "shared"
        case .each: "each"
        case .one: "one"
        }
    }

    /// The people it lands on, without repeats, in order.
    var members: [UUID] {
        switch self {
        case .shared: return []
        case .one(let member): return [member]
        case .each(let members):
            var seen = Set<UUID>()
            return members.filter { seen.insert($0).inserted }
        }
    }
}

/// The rows of one packing line. `id` is the line's own link, or the row's id when it stands alone.
struct PackLine: Identifiable, Equatable {
    enum Kind: Equatable { case shared, each, one(UUID) }

    let id: UUID
    /// Never empty. More than one only for Each person.
    let items: [PackingItem]

    init?(id: UUID, items: [PackingItem]) {
        guard !items.isEmpty else { return nil }
        self.id = id; self.items = items
    }

    private var first: PackingItem { items[0] }
    var kind: Kind {
        if first.packGroup != nil { return .each }
        return first.memberID.map(Kind.one) ?? .shared
    }
    var name: String { first.item }
    /// An older build can move one copy's category; the first one set speaks for the line.
    var category: String? { items.lazy.compactMap { $0.category?.nilIfBlank }.first }
    var quantity: Int { first.quantity }
    var memberIDs: [UUID] { items.compactMap(\.memberID) }
    var counts: PackingModel.Counts { PackingModel.counts(items) }
    var audience: PackAudience {
        switch kind {
        case .shared: .shared
        case .each: .each(memberIDs)
        case .one(let member): .one(member)
        }
    }
}

struct MergeCandidate: Equatable, Identifiable {
    let name: String
    let items: [PackingItem]
    var id: String { name.lowercased() }
    /// How many lists it is on (the shared one counts as a list).
    var lists: Int { Set(items.map(\.memberID)).count }
    var category: String? { items.lazy.compactMap { $0.category?.nilIfBlank }.first }
    var quantity: Int { items.map(\.quantity).max() ?? 1 }
}

struct ChildTicks: Equatable, Identifiable {
    let child: FamilyMember
    let items: [PackingItem]
    var id: UUID { child.id }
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
