import Foundation

/// One block in a Problem's rich document (Notion-style). Stored as a JSON
/// array in fam_issues.content. All payload fields are optional so block types
/// can evolve without breaking decoding of older rows.
///
/// `fam_trips.notes_content` is SHARED with Carousel, which writes the full
/// RichBlocks format (quote, callout, toggle, table, bookmark, heading levels,
/// indent, columns, children, richer runs). So decoding is tolerant and lossless:
/// a type Horizon doesn't know becomes `.unsupported` (shown read-only) with its
/// raw name kept in `rawType`, and every key Horizon doesn't model is kept in
/// `extra` and written back unchanged. Never drop either on encode.
struct ContentBlock: Identifiable, Codable, Hashable {
    var id: UUID
    var type: ContentBlockType
    var text: String?       // heading / text / todo / timeline body
    var checked: Bool?      // todo
    var label: String?      // keyFact label / contact name / timeline title
    var value: String?      // keyFact value
    var role: String?       // contact role / org
    var phone: String?      // contact
    var email: String?      // contact
    var date: String?       // timeline "YYYY-MM-DD"
    var filePath: String?   // image (storage path)
    var fileName: String?   // image
    var color: String?      // optional text color (hex) for text-bearing blocks
    var bgColor: String?    // optional background highlight (hex)
    var bold: Bool?         // whole-block bold
    var italic: Bool?       // whole-block italic
    var runs: [RichRun]?    // inline-styled text runs (rich text); `text` mirrors plain
    /// The stored `type` string when Horizon doesn't know it (`type == .unsupported`).
    var rawType: String?
    /// Keys Horizon doesn't model (or couldn't read), kept verbatim for the round trip.
    var extra: [String: JSONValue] = [:]

    init(type: ContentBlockType) {
        self.id = UUID()
        self.type = type
        switch type {
        case .todo: checked = false
        default: break
        }
    }

    var textValue: String {
        get { text ?? "" }
        set { text = newValue }
    }

    /// The type string written to the database.
    var storedType: String { type == .unsupported ? (rawType ?? type.rawValue) : type.rawValue }

    /// A copy with a fresh id, for the "Duplicate" action. Nested RichBlocks
    /// children (kept in `extra["children"]`) get fresh ids too.
    func duplicated() -> ContentBlock {
        var c = self; c.id = UUID(); c.extra["id"] = nil
        if let kids = c.extra["children"] { c.extra["children"] = Self.reIdentified(kids) }
        return c
    }

    /// The id as stored: a non-UUID id lives in `extra["id"]`.
    var storedID: JSONValue { extra["id"] ?? .string(id.uuidString) }

    /// Ids of nested children (any depth), as stored.
    var childIDs: [JSONValue] { extra["children"].map(Self.nestedIDs) ?? [] }

    /// This block's id and every nested child id.
    var storedIDs: [JSONValue] { [storedID] + childIDs }

    private static func nestedIDs(_ v: JSONValue) -> [JSONValue] {
        guard case .array(let kids) = v else { return [] }
        return kids.flatMap { kid -> [JSONValue] in
            guard case .object(let o) = kid else { return [] }
            return (o["id"].map { [$0] } ?? []) + (o["children"].map(nestedIDs) ?? [])
        }
    }

    /// A children array with a fresh id on every nested block, at any depth.
    static func reIdentified(_ v: JSONValue) -> JSONValue {
        guard case .array(let kids) = v else { return v }
        return .array(kids.map { kid in
            guard case .object(var o) = kid else { return kid }
            if o["id"] != nil { o["id"] = .string(UUID().uuidString.lowercased()) }
            if let grand = o["children"] { o["children"] = reIdentified(grand) }
            return .object(o)
        })
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, type, text, checked, label, value, role, phone, email, date
        case filePath, fileName, color, bgColor, bold, italic, runs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let all = try decoder.container(keyedBy: AnyCodingKey.self)
        var extra: [String: JSONValue] = [:]
        for key in all.allKeys where CodingKeys(rawValue: key.stringValue) == nil {
            extra[key.stringValue] = try all.decode(JSONValue.self, forKey: key)
        }
        /// A modeled key whose value isn't the expected shape is kept raw rather
        /// than failing the whole document (and the whole trips list).
        func field<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            guard c.contains(key) else { return nil }
            if let v = try? c.decodeIfPresent(T.self, forKey: key) { return v }
            if let raw = try? all.decode(JSONValue.self, forKey: AnyCodingKey(key.rawValue)), raw != .null {
                extra[key.rawValue] = raw
            }
            return nil
        }
        if let u = try? c.decode(UUID.self, forKey: .id) {
            id = u
        } else {
            id = UUID()
            if let raw = try? all.decode(JSONValue.self, forKey: AnyCodingKey("id")) { extra["id"] = raw }
        }
        let rawTypeValue = try? all.decodeIfPresent(JSONValue.self, forKey: AnyCodingKey("type"))
        switch rawTypeValue {
        case .string(let name)?:
            if let known = ContentBlockType(rawValue: name), known != .unsupported { type = known }
            else { type = .unsupported; rawType = name }
        case nil, .null?:
            type = .text            // missing type: plain text, as RichBlocks reads it
        case let odd?:
            type = .unsupported     // not a string: keep it verbatim, show read-only
            extra["type"] = odd
        }
        text     = field(String.self, .text)
        checked  = field(Bool.self, .checked)
        label    = field(String.self, .label)
        value    = field(String.self, .value)
        role     = field(String.self, .role)
        phone    = field(String.self, .phone)
        email    = field(String.self, .email)
        date     = field(String.self, .date)
        filePath = field(String.self, .filePath)
        fileName = field(String.self, .fileName)
        color    = field(String.self, .color)
        bgColor  = field(String.self, .bgColor)
        bold     = field(Bool.self, .bold)
        italic   = field(Bool.self, .italic)
        runs     = field([RichRun].self, .runs)
        self.extra = extra
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyCodingKey.self)
        var written: Set<String> = []
        func put<T: Encodable>(_ v: T?, _ key: CodingKeys) throws {
            guard let v else { return }
            try c.encode(v, forKey: AnyCodingKey(key.rawValue)); written.insert(key.rawValue)
        }
        // A block whose original id wasn't a UUID keeps it (unless duplicated).
        if case .string = extra["id"] { } else { try put(id, .id) }
        if type == .unsupported, rawType == nil, extra["type"] != nil { } else { try put(storedType, .type) }
        try put(text, .text); try put(checked, .checked); try put(label, .label)
        try put(value, .value); try put(role, .role); try put(phone, .phone)
        try put(email, .email); try put(date, .date); try put(filePath, .filePath)
        try put(fileName, .fileName); try put(color, .color); try put(bgColor, .bgColor)
        try put(bold, .bold); try put(italic, .italic); try put(runs, .runs)
        for (k, v) in extra where !written.contains(k) {
            try c.encode(v, forKey: AnyCodingKey(k))
        }
    }
}

enum ContentBlockType: String, Codable, CaseIterable, Identifiable {
    case heading, text, todo, bullet, numbered, code, keyFact = "keyfact", contact, timeline, image, link, divider
    /// A block another app wrote (Carousel's quote, callout, toggle, table,
    /// bookmark, or anything newer). Never offered in a menu; shown read-only and
    /// written back exactly as it came (`ContentBlock.rawType` / `extra`).
    case unsupported

    /// What menus offer: everything Horizon can create (never `.unsupported`).
    static var allCases: [ContentBlockType] {
        [.heading, .text, .todo, .bullet, .numbered, .code, .keyFact, .contact, .timeline, .image, .link, .divider]
    }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .heading:  "Heading"
        case .text:     "Text"
        case .todo:     "To-do"
        case .bullet:   "Bulleted List"
        case .numbered: "Numbered List"
        case .code:     "Code"
        case .keyFact:  "Key Fact"
        case .contact:  "Contact"
        case .timeline: "Timeline Entry"
        case .image:    "Attachment"
        case .link:     "Link"
        case .divider:  "Divider"
        case .unsupported: "Other Block"
        }
    }

    var icon: String {
        switch self {
        case .heading:  "textformat.size.larger"
        case .text:     "text.alignleft"
        case .todo:     "checklist"
        case .bullet:   "list.bullet"
        case .numbered: "list.number"
        case .code:     "chevron.left.forwardslash.chevron.right"
        case .keyFact:  "number.square"
        case .contact:  "person.crop.circle"
        case .timeline: "calendar.badge.clock"
        case .image:    "paperclip"
        case .link:     "link"
        case .divider:  "minus"
        case .unsupported: "square.dashed"
        }
    }

    /// Block types whose text can carry a custom color.
    var supportsTextColor: Bool {
        switch self {
        case .text, .heading, .todo, .bullet, .numbered, .code: true
        default: false
        }
    }

    /// Block types that accept a background highlight (everything but rules/images).
    var supportsBackground: Bool {
        switch self {
        case .divider, .image, .unsupported: false
        default: true
        }
    }

    /// Whole-block bold/italic only applies to plain text-bearing blocks.
    var supportsTextStyle: Bool { supportsTextColor }
}

/// A small palette of named text colors for rich blocks. Stored as hex on the
/// block so it survives JSON round-trips and renders the same on iOS and Mac.
enum BlockTextColor: String, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple, gray

    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var hex: String {
        switch self {
        case .red:    "#E25D5D"
        case .orange: "#E8915B"
        case .yellow: "#D9A92E"
        case .green:  "#4FA86B"
        case .blue:   "#4A90E2"
        case .purple: "#9B7BD4"
        case .gray:   "#8A8A8E"
        }
    }
}
