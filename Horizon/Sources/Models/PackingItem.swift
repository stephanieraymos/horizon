import Foundation

/// A packing category with an editable icon (mirror of `fam_packing_categories`).
struct PackingCategoryItem: Codable, Identifiable, Hashable {
    let id: UUID
    var familyID: UUID
    var name: String
    var icon: String
    var sort: Int

    enum CodingKeys: String, CodingKey {
        case id
        case familyID = "family_id"
        case name, icon, sort
    }

    init(id: UUID = UUID(), familyID: UUID, name: String, icon: String = "shippingbox", sort: Int = 0) {
        self.id = id; self.familyID = familyID; self.name = name; self.icon = icon; self.sort = sort
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        familyID = try c.decode(UUID.self, forKey: .familyID)
        name = try c.decode(String.self, forKey: .name)
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "shippingbox"
        sort = try c.decodeIfPresent(Int.self, forKey: .sort) ?? 0
    }
}

/// Mirror of `fam_trip_packing`. `memberID` is required; `category` is free text
/// (matched against fam_packing_categories for its icon).
struct PackingItem: Codable, Identifiable, Hashable {
    let id: UUID
    var tripID: UUID
    /// Owner of the item, or nil for a Shared item (one row for the whole group).
    var memberID: UUID?
    var item: String
    var checked: Bool
    var autoSuggested: Bool
    var category: String?
    /// How many to pack, 1...99. 1 means "no number" and is not shown.
    var quantity: Int
    /// Links the copies of an "Each person" item (one row per traveller, ticked separately).
    var packGroup: UUID?
    /// Who ticked it and when, stamped by the database. Read-only: never encoded, because an
    /// upsert that sent them would overwrite the stamp.
    var checkedBy: UUID?
    var checkedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case tripID = "trip_id"
        case memberID = "member_id"
        case item, checked
        case autoSuggested = "auto_suggested"
        case category, quantity
        case packGroup = "pack_group"
        case checkedBy = "checked_by"
        case checkedAt = "checked_at"
    }

    init(id: UUID = UUID(), tripID: UUID, memberID: UUID?, item: String,
         checked: Bool = false, autoSuggested: Bool = false, category: String? = nil,
         quantity: Int = 1, packGroup: UUID? = nil, checkedBy: UUID? = nil, checkedAt: Date? = nil) {
        self.id = id; self.tripID = tripID; self.memberID = memberID
        self.item = item; self.checked = checked
        self.autoSuggested = autoSuggested; self.category = category
        self.quantity = quantity; self.packGroup = packGroup
        self.checkedBy = checkedBy; self.checkedAt = checkedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        tripID = try c.decode(UUID.self, forKey: .tripID)
        memberID = try c.decodeIfPresent(UUID.self, forKey: .memberID)
        item = try c.decode(String.self, forKey: .item)
        checked = try c.decodeIfPresent(Bool.self, forKey: .checked) ?? false
        autoSuggested = try c.decodeIfPresent(Bool.self, forKey: .autoSuggested) ?? false
        category = try c.decodeIfPresent(String.self, forKey: .category)
        quantity = try c.decodeIfPresent(Int.self, forKey: .quantity) ?? 1
        packGroup = try c.decodeIfPresent(UUID.self, forKey: .packGroup)
        checkedBy = try c.decodeIfPresent(UUID.self, forKey: .checkedBy)
        checkedAt = try c.decodeIfPresent(Date.self, forKey: .checkedAt)
    }

    func encode(to encoder: Encoder) throws {
        try encodeOriginalColumns(to: encoder)
        // Always both, with an explicit null group: in a bulk insert a key that only some rows carry is
        // sent as NULL for the others, which quantity's NOT NULL refuses.
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(quantity, forKey: .quantity)
        if let packGroup { try c.encode(packGroup, forKey: .packGroup) }
        else { try c.encodeNil(forKey: .packGroup) }
    }

    /// The columns that existed before quantity and pack_group (see `PackingWrites`).
    fileprivate func encodeOriginalColumns(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(tripID, forKey: .tripID)
        // Encode an explicit null when nil (Shared) so an upsert actually
        // clears the previous person instead of leaving the column unchanged.
        if let memberID { try c.encode(memberID, forKey: .memberID) }
        else { try c.encodeNil(forKey: .memberID) }
        try c.encode(item, forKey: .item)
        try c.encode(checked, forKey: .checked)
        try c.encode(autoSuggested, forKey: .autoSuggested)
        try c.encodeIfPresent(category, forKey: .category)
    }
}

/// What an edit changed on ONE existing row. Only these fields are written: `checked` and `pack_group`
/// are never part of an edit, so a copy read before somebody ticked it cannot untick it. A cleared person
/// (Shared) or category (Other) is an explicit null; an omitted key would leave the old value.
struct PackingPatch: Encodable, Equatable {
    private(set) var item: String?
    private(set) var memberID: UUID??
    private(set) var category: String??
    private(set) var quantity: Int?

    init(from old: PackingItem, to new: PackingItem) {
        if new.item != old.item { item = new.item }
        if new.memberID != old.memberID { memberID = .some(new.memberID) }
        if new.category?.nilIfBlank != old.category?.nilIfBlank { category = .some(new.category?.nilIfBlank) }
        if new.quantity != old.quantity { quantity = new.quantity }
    }

    var isEmpty: Bool { item == nil && memberID == nil && category == nil && quantity == nil }

    func applied(to row: PackingItem) -> PackingItem {
        var out = row
        if let item { out.item = item }
        if let memberID { out.memberID = memberID }
        if let category { out.category = category }
        if let quantity { out.quantity = quantity }
        return out
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: PackingItem.CodingKeys.self)
        if let item { try c.encode(item, forKey: .item) }
        if let memberID { try c.encode(memberID, forKey: .memberID) }     // encodes null when cleared
        if let category { try c.encode(category, forKey: .category) }
        if let quantity { try c.encode(quantity, forKey: .quantity) }
    }
}

/// A packing row without the quantity and pack_group columns, for a database that lacks them.
struct OriginalPackingRow: Encodable {
    let row: PackingItem
    func encode(to encoder: Encoder) throws { try row.encodeOriginalColumns(to: encoder) }
}
