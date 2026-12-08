import Foundation
import Supabase

/// Outcome of a guarded `fam_trips.notes_content` save.
enum TripNotesSaveResult: Equatable {
    /// Written; `token` is the row's new `updated_at`.
    case saved(token: String?)
    /// Someone (Carousel, another device) changed the notes since this copy was
    /// loaded. Nothing was written.
    case conflict(theirs: [ContentBlock], token: String)
    case failed(String)
}

/// The server's notes for one trip, as last read.
struct TripNotesServerCopy: Equatable, Decodable {
    /// Nil when the column is null — or when it is `unreadable`.
    var notes: [ContentBlock]?
    /// The column holds something Horizon can't decode. Never save over it.
    var unreadable = false
    var token: String

    init(notes: [ContentBlock]?, unreadable: Bool = false, token: String) {
        self.notes = notes; self.unreadable = unreadable; self.token = token
    }

    private enum CodingKeys: String, CodingKey { case notes = "notes_content", token = "updated_at" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        (notes, unreadable) = TripNotesSync.decodeNotes(c, forKey: .notes)
        token = try c.decode(String.self, forKey: .token)
    }
}

/// The two server calls the guarded notes save makes. `live` talks to Supabase;
/// tests inject fakes.
struct TripNotesIO {
    /// Writes the notes only if the row's `updated_at` still equals `token`.
    /// Returns the new `updated_at`, or nil when no row matched (moved or refused).
    var write: @MainActor @Sendable (_ tripID: UUID, _ blocks: [ContentBlock], _ token: String) async throws -> String?
    /// The row's current notes and `updated_at`, or nil when it can't be seen.
    var read: @MainActor @Sendable (_ tripID: UUID) async throws -> TripNotesServerCopy?

    static let live = TripNotesIO(
        write: { tripID, blocks, token in
            struct Payload: Encodable { let notes_content: [ContentBlock] }
            struct Stamp: Decodable { let updated_at: String }
            // Ask for the row back: a filtered-out UPDATE is a silent 204.
            let rows: [Stamp] = try await supabase.from("fam_trips")
                .update(Payload(notes_content: blocks))
                .eq("id", value: tripID)
                .eq("updated_at", value: token)
                .select("updated_at")
                .execute().value
            return rows.first?.updated_at
        },
        read: { tripID in
            let rows: [TripNotesServerCopy] = try await supabase.from("fam_trips")
                .select("notes_content,updated_at")
                .eq("id", value: tripID)
                .limit(1)
                .execute().value
            return rows.first
        }
    )
}

enum TripNotesSync {
    static let unreadableMessage = "These notes can't be read here; edit them in Carousel."

    /// Reads `notes_content` telling "absent / null" apart from "present but not
    /// decodable" — the second must never look empty, or a save would replace it.
    static func decodeNotes<K: CodingKey>(_ c: KeyedDecodingContainer<K>,
                                          forKey key: K) -> (notes: [ContentBlock]?, unreadable: Bool) {
        guard c.contains(key), (try? c.decodeNil(forKey: key)) == false else { return (nil, false) }
        if let blocks = try? c.decode([ContentBlock].self, forKey: key) { return (uniqueIDs(blocks), false) }
        return (nil, true)
    }

    /// The document with no two top-level blocks sharing an id (RichBlocks 3fcb9d7).
    /// `ForEach($blocks)` is undefined with duplicate ids: keystrokes land in the
    /// other block and Return inserts after the first copy. A repeat gets an id
    /// DERIVED from its own, so every read of the same column gives the same ids
    /// and the editor's base still equals a fresh server read (the save guard).
    static func uniqueIDs(_ blocks: [ContentBlock]) -> [ContentBlock] {
        let all = Set(blocks.map(\.id))
        guard all.count < blocks.count else { return blocks }
        var seen = Set<UUID>()
        var out = blocks
        for i in out.indices where !seen.insert(out[i].id).inserted {
            var bytes = out[i].id.uuid
            var candidate = out[i].id
            repeat {
                bytes.15 &+= 1
                if bytes.15 == 0 { bytes.14 &+= 1 }
                candidate = UUID(uuid: bytes)
            } while all.contains(candidate) || seen.contains(candidate)
            out[i].id = candidate
            seen.insert(candidate)
        }
        return out
    }

    /// Nil and an empty document are the same notes.
    static func sameNotes(_ a: [ContentBlock]?, _ b: [ContentBlock]?) -> Bool {
        (a ?? []) == (b ?? [])
    }

    /// Whether the editor holds edits a save would write: both sides are compared
    /// after `cleaned`, the normalisation a save applies, so opening notes and
    /// changing nothing (or adding an empty line) never counts.
    static func hasUnsavedChanges(blocks: [ContentBlock], base: [ContentBlock]?) -> Bool {
        !sameNotes(BlockDocumentEditor.cleaned(blocks), BlockDocumentEditor.cleaned(base ?? []))
    }

    /// What the editor holds after she answers the conflict alert: the new
    /// document, and the server version it is now based on.
    static func resolve(theirs: [ContentBlock], token: String, keepBoth: Bool,
                        mine: [ContentBlock]) -> (blocks: [ContentBlock], base: [ContentBlock], token: String) {
        (keepBoth ? keepingBoth(theirs: theirs, mine: mine) : theirs, theirs, token)
    }

    /// "Keep both": their document, then every block of mine that isn't the SAME
    /// block, unchanged, in theirs. Same means same id and same content; both
    /// sides are compared reconciled (`text` rebuilt from runs, as a save writes
    /// it), so a Carousel block whose mirror disagrees with its runs is still
    /// recognised and not appended a second time. Comparing ignoring ids dropped
    /// her own blank lines (and any line equal to one of theirs). Mine keep their
    /// order; a block whose id — or any nested child id — clashes is re-identified.
    static func keepingBoth(theirs: [ContentBlock], mine: [ContentBlock]) -> [ContentBlock] {
        var theirsLeft: [ContentBlock: Int] = [:]
        for b in theirs { theirsLeft[BlockSmartEdit.reconciled(b), default: 0] += 1 }
        var ids = Set(theirs.flatMap(\.storedIDs))
        var merged = theirs
        for block in mine {
            let key = BlockSmartEdit.reconciled(block)
            if let n = theirsLeft[key], n > 0 { theirsLeft[key] = n - 1; continue }
            var b = block
            if ids.contains(b.storedID) { b.id = UUID(); b.extra["id"] = nil }
            if b.childIDs.contains(where: ids.contains), let kids = b.extra["children"] {
                b.extra["children"] = ContentBlock.reIdentified(kids)
            }
            ids.formUnion(b.storedIDs)
            merged.append(b)
        }
        return merged
    }
}

/// When the notes editor may seed itself from the server. Its `.task` re-runs
/// every time the view reappears (switching tabs and back, a cover closing), and
/// re-seeding then would replace unsaved typing with the server copy. So the
/// editor seeds exactly once, from the first load that succeeds; after that no
/// load starts and no late result is applied.
struct TripNotesLoadGate: Equatable {
    enum Outcome: Equatable {
        /// Put this copy in the editor (the first successful load).
        case seed
        /// Show "Couldn't Load Notes" with Try Again.
        case showError
        /// Do nothing: already seeded, a newer load superseded this one, or it
        /// was cancelled by leaving the screen (the next appear loads again).
        case ignore
    }

    private(set) var seeded = false
    private var latest = 0

    /// Starts a load (on appear or Try Again). Nil once the editor holds a
    /// loaded copy: her edits are never replaced by a reload.
    mutating func begin() -> Int? {
        guard !seeded else { return nil }
        latest += 1
        return latest
    }

    /// Allows one more seeding load. Only for a screen with no editor (the
    /// "Notes Can't Be Shown" state), where there are no edits to replace.
    mutating func reopen() { seeded = false }

    mutating func finish(_ load: Int, succeeded: Bool, cancelled: Bool = false) -> Outcome {
        guard !seeded, load == latest else { return .ignore }
        if succeeded { seeded = true; return .seed }
        return cancelled ? .ignore : .showError
    }

    /// Leaving the screen mid-load cancels the task; that is not a load failure.
    /// URLSession reports it as `URLError.cancelled` rather than `CancellationError`.
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if (error as? URLError)?.code == .cancelled { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }
}

/// Unsaved trip-note edits, held by `TripsStore` (app root) so they outlive the
/// editor's view tree (horizon#12): a tab re-tap pops the stack, and the sidebar
/// shell's `.id(selection)` remounts the whole tab, either of which used to throw
/// her typing away silently. Each draft keeps the base and `updated_at` it was
/// typed against, so a save from a restored draft still goes through the guard
/// and still raises "Notes changed elsewhere". In memory only.
struct TripNotesDraft: Equatable {
    var blocks: [ContentBlock]
    var base: [ContentBlock]?
    var token: String?
}

struct TripNotesDrafts {
    private var byTrip: [UUID: TripNotesDraft] = [:]

    func draft(for tripID: UUID) -> TripNotesDraft? { byTrip[tripID] }

    /// Records the editor's state: kept while it holds unsaved changes,
    /// forgotten once it matches its base again.
    mutating func update(_ tripID: UUID, blocks: [ContentBlock], base: [ContentBlock]?, token: String?) {
        if TripNotesSync.hasUnsavedChanges(blocks: blocks, base: base) {
            byTrip[tripID] = TripNotesDraft(blocks: blocks, base: base, token: token)
        } else {
            byTrip[tripID] = nil
        }
    }

    /// Saved, or discarded.
    mutating func clear(_ tripID: UUID) { byTrip[tripID] = nil }
}

/// The trip's row came back empty when the editor asked for its notes.
struct TripNotesLoadError: LocalizedError {
    var errorDescription: String? { "This trip's notes couldn't be loaded. It may have been deleted, or you may not have access." }
}
