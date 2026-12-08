import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// What the on-device model returns for one chunk, in plain Swift so the
/// mapping and its tests don't need FoundationModels (horizon#5). `when` is the
/// note's own words; `CaptureDatePhrase` turns it into a due date.
struct OnDeviceCaptureRaw: Equatable {
    struct Packing: Equatable { var item: String; var person: String }
    struct Todo: Equatable { var title: String; var when: String? }
    struct Shopping: Equatable { var item: String; var store: String?; var quantity: String? }
    var packing: [Packing] = []
    var todos: [Todo] = []
    var shopping: [Shopping] = []
}

enum OnDeviceCaptureMapping {
    /// Merges the chunks into the same `ParsedCapture` the edge function returns,
    /// dropping blank items and resolving "when" phrases in code.
    static func parsedCapture(_ chunks: [OnDeviceCaptureRaw], travelers: [String],
                              today: Date = Date(), calendar: Calendar = .current) -> ParsedCapture {
        func clean(_ s: String?) -> String? {
            s?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        }
        var out = ParsedCapture()
        for raw in chunks {
            for p in raw.packing {
                guard let item = clean(p.item) else { continue }
                out.packing.append(ParsedPacking(item: item, person: person(p.person, travelers: travelers)))
            }
            for t in raw.todos {
                guard let title = clean(t.title) else { continue }
                out.todos.append(ParsedTodo(title: title,
                                            due: CaptureDatePhrase.resolve(clean(t.when), today: today, calendar: calendar)))
            }
            for s in raw.shopping {
                guard let item = clean(s.item) else { continue }
                out.shopping.append(ParsedShopping(item: item, store: clean(s.store), quantity: clean(s.quantity)))
            }
        }
        return out
    }

    /// The edge function's contract: "me", "everyone", or an exact traveler name.
    /// Anything else the model invents becomes "everyone".
    static func person(_ raw: String, travelers: [String]) -> String {
        let n = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["me", "myself", "i", "my", "mine"].contains(n.lowercased()) { return "me" }
        if let t = travelers.first(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) { return t }
        return "everyone"
    }
}

/// Splits a note into chunks the on-device model can take whole, and refuses
/// notes too long for it (they go to the server instead). The model's context
/// (~4k tokens) is shared by the instructions, the schema, the note and the
/// output, so each chunk is kept small and parsed in its own session.
enum CaptureInput {
    /// Notes longer than this are not tried on device at all.
    static let maxOnDeviceCharacters = 3_000
    static let chunkCharacters = 800

    static func chunks(_ text: String, limit: Int = chunkCharacters) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        // Sentences (and dictated lines) are the split points; a sentence longer
        // than the limit is split on commas, then on spaces.
        var sentences: [String] = []
        trimmed.enumerateSubstrings(in: trimmed.startIndex..., options: .bySentences) { s, _, _, _ in
            if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { sentences.append(s) }
        }
        if sentences.isEmpty { sentences = [trimmed] }
        var pieces: [String] = []
        for s in sentences {
            if s.count <= limit { pieces.append(s); continue }
            pieces.append(contentsOf: pack(s.components(separatedBy: ","), separator: ",", limit: limit)
                .flatMap { $0.count <= limit ? [$0] : pack($0.components(separatedBy: " "), separator: " ", limit: limit) })
        }
        return pack(pieces, separator: " ", limit: limit)
    }

    private static func pack(_ parts: [String], separator: String, limit: Int) -> [String] {
        var out: [String] = []
        var current = ""
        for raw in parts {
            let p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.isEmpty else { continue }
            let joined = current.isEmpty ? p : current + separator + (separator == "," ? " " : "") + p
            if joined.count <= limit || current.isEmpty {
                current = joined
            } else {
                out.append(current)
                current = p
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
@Generable(description: "Trip items found in a short note")
struct OnDeviceCaptureOutput {
    @Guide(description: "Physical things to pack, bring or wear on the trip")
    var packing: [PackingItem]
    @Guide(description: "Tasks or reminders to DO, not things to pack or buy")
    var todos: [TodoItem]
    @Guide(description: "Things to buy")
    var shopping: [ShoppingItem]

    @Generable
    struct PackingItem {
        @Guide(description: "The thing to pack, short, no leading verb, e.g. 'sunscreen'")
        var item: String
        @Guide(description: "'me' if the speaker means themselves, an exact traveler name if one is named, otherwise 'everyone'")
        var person: String
    }

    @Generable
    struct TodoItem {
        @Guide(description: "The task, imperative and concise, e.g. 'Charge car to 80%'")
        var title: String
        @Guide(description: "The note's exact words for when to do it, e.g. 'the night before we leave' or 'next Friday'. Empty if no time is mentioned. Never calculate a date.")
        var when: String?
    }

    @Generable
    struct ShoppingItem {
        @Guide(description: "The thing to buy, no leading verb, e.g. 'apples'")
        var item: String
        @Guide(description: "The store if one is named, e.g. 'Walmart'")
        var store: String?
        @Guide(description: "A quantity if stated, e.g. '2 lbs'")
        var quantity: String?
    }

    var raw: OnDeviceCaptureRaw {
        OnDeviceCaptureRaw(
            packing: packing.map { .init(item: $0.item, person: $0.person) },
            todos: todos.map { .init(title: $0.title, when: $0.when) },
            shopping: shopping.map { .init(item: $0.item, store: $0.store, quantity: $0.quantity) })
    }
}
#endif

/// The on-device engine (horizon#5): Apple's Foundation Models, behind an
/// availability check. Throws on anything short of a clean answer (refusal,
/// guardrail, context overflow, decoding failure), and the router then calls
/// the `parse-capture` edge function, which stays the fallback.
enum OnDeviceCaptureParser {
    struct Unavailable: Error {}

    /// True only when the system model can run right now (eligible device,
    /// Apple Intelligence on, model downloaded).
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            return SystemLanguageModel.default.availability == .available
        }
        #endif
        return false
    }

    /// "on_device:ios<major.minor>" — the `parsed_by` tag of issue 12.
    static var parsedByTag: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "on_device:ios\(v.majorVersion).\(v.minorVersion)"
    }

    static func instructions(_ context: CaptureParser.Context) -> String {
        [
            "You sort a short spoken or typed note about a trip into packing, todos and shopping.",
            "Every distinct item goes in exactly one list. 'buy/pick up/get … at <store>' is shopping. 'pack/bring/wear/take' is packing. 'remember to/need to/charge/book/call/confirm' is a todo.",
            "Keep item text short and clean; drop filler and leading verbs. Never invent items that are not in the note.",
            context.travelers.isEmpty ? "" : "Travelers: \(context.travelers.joined(separator: ", ")).",
            context.currentMemberName.map { "The speaker ('me') is \($0)." } ?? "",
            context.stores.isEmpty ? "" : "Known stores: \(context.stores.joined(separator: ", ")).",
        ].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func parse(text: String, context: CaptureParser.Context, today: Date = Date()) async throws -> ParsedCapture {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *), isAvailable {
            var raws: [OnDeviceCaptureRaw] = []
            for chunk in CaptureInput.chunks(text) {
                // A fresh session per chunk: a transcript that grows across chunks
                // would eat the context window the split exists to protect.
                let session = LanguageModelSession(instructions: instructions(context))
                let response = try await session.respond(to: chunk, generating: OnDeviceCaptureOutput.self,
                                                         options: GenerationOptions(temperature: 0))
                raws.append(response.content.raw)
            }
            return OnDeviceCaptureMapping.parsedCapture(raws, travelers: context.travelers, today: today)
        }
        #endif
        throw Unavailable()
    }
}
