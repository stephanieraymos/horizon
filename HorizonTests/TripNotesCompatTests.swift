import XCTest
import SwiftUI
import UIKit
@testable import Horizon

/// horizon#11: `fam_trips.notes_content` is shared with Carousel (RichBlocks).
final class TripNotesCompatTests: XCTestCase {

    // A document as Carousel writes it: block types Horizon doesn't know, extra
    // keys on known blocks, richer runs, nested children, a table.
    static let carouselNotes = """
    [
      {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E01","type":"heading","text":"Booking call","level":2},
      {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E02","type":"quote","text":"Ask about the club level",
       "runs":[{"text":"Ask about ","bold":true},{"text":"the club level","link":"https://example.com","strike":true}]},
      {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E03","type":"callout","emoji":"💡","text":"Deposit due",
       "children":[{"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E04","type":"bullet","text":"$200","indent":1}]},
      {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E05","type":"toggle","text":"Rooms","collapsed":true},
      {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E06","type":"table","table":{"rows":[["Hotel","Total"],["GC",1482.99]],"header":true}},
      {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E07","type":"bookmark","value":"https://disneyland.com","column":1},
      {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E08","type":"hologram3d","payload":{"n":3,"ok":false,"tags":["a",null]}},
      {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E09","type":"todo","text":"Call back","checked":false,"indent":2,"color":"#FF0000"},
      {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E0A","type":"code","text":"x","language":"swift"}
    ]
    """

    static func tripJSON(id: String, notes: String) -> String {
        """
        {"id":"\(id)","family_id":"11111111-2222-3333-4444-555555555555","name":"Disneyland",
         "updated_at":"2026-12-04T10:00:00Z","notes_content":\(notes)}
        """
    }

    private func decoder() -> JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }

    private func jsonObject(_ data: Data) throws -> NSObject {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSObject)
    }

    // MARK: H1 — unknown blocks decode, show, and survive a save

    func testTripsListWithCarouselBlocksDecodes() throws {
        let list = "[\(Self.tripJSON(id: "AAAAAAAA-0000-0000-0000-000000000001", notes: Self.carouselNotes)),"
            + "\(Self.tripJSON(id: "AAAAAAAA-0000-0000-0000-000000000002", notes: "[]"))]"
        let trips = try decoder().decode([Trip].self, from: Data(list.utf8))
        XCTAssertEqual(trips.count, 2)
        let notes = try XCTUnwrap(trips[0].notesContent)
        XCTAssertEqual(notes.count, 9)
        XCTAssertEqual(notes.map(\.type), [.heading, .unsupported, .unsupported, .unsupported, .unsupported,
                                           .unsupported, .unsupported, .todo, .code])
        XCTAssertEqual(notes[1].rawType, "quote")
        XCTAssertEqual(notes[6].rawType, "hologram3d")
        XCTAssertEqual(notes[1].text, "Ask about the club level")   // placeholder preview has text
        XCTAssertEqual(trips[0].updatedAtToken, "2026-12-04T10:00:00Z")
    }

    func testRoundTripKeepsEveryKeyAndValue() throws {
        let original = Data(Self.carouselNotes.utf8)
        let blocks = try JSONDecoder().decode([ContentBlock].self, from: original)
        let reencoded = try JSONEncoder().encode(blocks)
        XCTAssertEqual(try jsonObject(reencoded), try jsonObject(original))
    }

    @MainActor
    func testEditingAKnownBlockKeepsTheUnknownOnes() throws {
        var blocks = try JSONDecoder().decode([ContentBlock].self, from: Data(Self.carouselNotes.utf8))
        blocks[7].checked = true
        blocks.append(ContentBlock(type: .text))
        let cleaned = BlockDocumentEditor.cleaned(blocks)
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(cleaned)) as? [[String: Any]])
        let types = out.compactMap { $0["type"] as? String }
        for t in ["quote", "callout", "toggle", "table", "bookmark", "hologram3d"] { XCTAssertTrue(types.contains(t), t) }
        let todo = try XCTUnwrap(out.first { $0["type"] as? String == "todo" })
        XCTAssertEqual(todo["checked"] as? Bool, true)
        XCTAssertEqual(todo["indent"] as? Int, 2)
        let callout = try XCTUnwrap(out.first { $0["type"] as? String == "callout" })
        XCTAssertEqual((callout["children"] as? [[String: Any]])?.first?["indent"] as? Int, 1)
    }

    func testOddShapesAreKeptNotFatal() throws {
        let odd = """
        [{"id":"not-a-uuid","type":7,"text":42,"checked":"yes"},
         {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E0B","text":"no type"}]
        """
        let blocks = try JSONDecoder().decode([ContentBlock].self, from: Data(odd.utf8))
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0].type, .unsupported)
        XCTAssertNil(blocks[0].text)
        XCTAssertEqual(blocks[1].type, .text)
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode([blocks[0]])) as? [[String: Any]])
        XCTAssertEqual(out[0]["id"] as? String, "not-a-uuid")
        XCTAssertEqual(out[0]["type"] as? Int, 7)
        XCTAssertEqual(out[0]["text"] as? Int, 42)
        XCTAssertEqual(out[0]["checked"] as? String, "yes")
    }

    func testUnsupportedIsNeverOffered() {
        XCTAssertFalse(ContentBlockType.allCases.contains(.unsupported))
        XCTAssertEqual(ContentBlockType.allCases.count, 12)
        XCTAssertFalse(ContentBlockType.unsupported.supportsBackground)
    }

    func testUnreadableNotesAreNotEmpty() throws {
        for bad in ["{\"x\":1}", "\"plain text\"", "42"] {
            let trips = try decoder().decode([Trip].self, from: Data(
                "[\(Self.tripJSON(id: "AAAAAAAA-0000-0000-0000-000000000004", notes: bad))]".utf8))
            XCTAssertEqual(trips.count, 1, bad)
            XCTAssertTrue(trips[0].notesUnreadable, bad)
            XCTAssertNil(trips[0].notesContent, bad)
        }
        for fine in ["null", "[]"] {
            let trips = try decoder().decode([Trip].self, from: Data(
                "[\(Self.tripJSON(id: "AAAAAAAA-0000-0000-0000-000000000005", notes: fine))]".utf8))
            XCTAssertFalse(trips[0].notesUnreadable, fine)
        }
        let absent = """
        [{"id":"AAAAAAAA-0000-0000-0000-000000000006","family_id":"11111111-2222-3333-4444-555555555555","name":"X"}]
        """
        XCTAssertFalse(try decoder().decode([Trip].self, from: Data(absent.utf8))[0].notesUnreadable)
    }

    func testDuplicateReIdsNestedChildren() throws {
        let json = """
        [{"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E10","type":"toggle","text":"Rooms",
          "children":[{"id":"c1","type":"text","text":"a",
                       "children":[{"id":"c2","type":"text","text":"b"}]}]}]
        """
        let block = try JSONDecoder().decode([ContentBlock].self, from: Data(json.utf8))[0]
        let copy = block.duplicated()
        XCTAssertNotEqual(copy.id, block.id)
        XCTAssertEqual(block.childIDs, [.string("c1"), .string("c2")])
        XCTAssertEqual(copy.childIDs.count, 2)
        XCTAssertTrue(Set(copy.childIDs).isDisjoint(with: block.childIDs))
        XCTAssertNotEqual(copy.childIDs[0], copy.childIDs[1])
        // Everything but the ids is unchanged.
        func stripIDs(_ v: JSONValue) -> JSONValue {
            switch v {
            case .array(let a): return .array(a.map(stripIDs))
            case .object(var o): o["id"] = nil; return .object(o.mapValues(stripIDs))
            default: return v
            }
        }
        XCTAssertEqual(copy.extra["children"].map(stripIDs), block.extra["children"].map(stripIDs))
        XCTAssertEqual(copy.text, block.text)
        XCTAssertEqual(copy.rawType, "toggle")
    }

    func testEditingTextKeepsRunExtras() throws {
        let runs = [RichRun(text: "Ask about ", bold: true),
                    try JSONDecoder().decode(RichRun.self, from: Data(
                        #"{"text":"the club level","link":"https://example.com","strike":true}"#.utf8))]
        XCTAssertFalse(runs[1].extra.isEmpty)
        let attr = NSMutableAttributedString(attributedString: RichTextConverter.attributed(
            runs, baseFont: PlatformFont.systemFont(ofSize: 17), baseColor: PlatformColor.label))
        // Edit the OTHER run's text: the linked run keeps its link and strike.
        attr.replaceCharacters(in: NSRange(location: 0, length: 3), with: "Please ask")
        let back = RichTextConverter.runs(from: attr, baseColor: PlatformColor.label)
        let linked = try XCTUnwrap(back.first { $0.text == "the club level" })
        XCTAssertEqual(linked.extra, runs[1].extra)
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(linked)) as? [String: Any])
        XCTAssertEqual(out["link"] as? String, "https://example.com")
        XCTAssertEqual(out["strike"] as? Bool, true)
        XCTAssertTrue(back.first { $0.text.hasPrefix("Please") }?.extra.isEmpty ?? false)
    }

    private func linkedRuns() throws -> [RichRun] {
        [RichRun(text: "Ask about ", bold: true),
         try JSONDecoder().decode(RichRun.self, from: Data(
            #"{"text":"the club level","link":"https://example.com","strike":true,"meta":{"b":[1,2.5,null],"a":"x"}}"#.utf8))]
    }

    /// Copy / drag archive the selection with NSKeyedArchiver; the extras value
    /// must be archivable and come back intact (a plain NSObject threw
    /// "unrecognized selector encodeWithCoder:").
    func testRunExtrasSurviveKeyedArchiving() throws {
        let runs = try linkedRuns()
        let attr = RichTextConverter.attributed(runs, baseFont: PlatformFont.systemFont(ofSize: 17),
                                                baseColor: PlatformColor.label)
        for secure in [false, true] {
            let data = try NSKeyedArchiver.archivedData(withRootObject: attr, requiringSecureCoding: secure)
            let back = try XCTUnwrap(NSKeyedUnarchiver.unarchivedObject(
                ofClasses: [NSAttributedString.self, NSString.self, NSDictionary.self, NSNumber.self,
                            PlatformFont.self, PlatformColor.self], from: data) as? NSAttributedString)
            XCTAssertEqual(back.string, attr.string)
            let decoded = RichTextConverter.runs(from: back, baseColor: PlatformColor.label)
            let linked = try XCTUnwrap(decoded.first { $0.text == "the club level" }, "secure \(secure)")
            XCTAssertEqual(linked.extra, runs[1].extra, "secure \(secure)")
            XCTAssertTrue(decoded.first { $0.text == "Ask about " }?.extra.isEmpty ?? false)
        }
    }

    /// Equal extras give an equal attribute value whatever their key order, so
    /// characters split and rejoined by edits coalesce back into one run.
    func testEqualExtrasMakeOneRun() throws {
        let a = try JSONDecoder().decode([String: JSONValue].self, from: Data(#"{"strike":true,"link":"u","m":{"y":1,"x":2}}"#.utf8))
        let b = try JSONDecoder().decode([String: JSONValue].self, from: Data(#"{"m":{"x":2,"y":1},"link":"u","strike":true}"#.utf8))
        XCTAssertEqual(RunExtraAttribute.value(for: a), RunExtraAttribute.value(for: b))
        XCTAssertNil(RunExtraAttribute.value(for: [:]))
        var one = RichRun(text: "ab"); one.extra = a
        var two = RichRun(text: "cd"); two.extra = b
        let attr = RichTextConverter.attributed([one, two], baseFont: PlatformFont.systemFont(ofSize: 17),
                                                baseColor: PlatformColor.label)
        let back = RichTextConverter.runs(from: attr, baseColor: PlatformColor.label)
        XCTAssertEqual(back.count, 1)
        XCTAssertEqual(back.first?.text, "abcd")
        XCTAssertEqual(back.first?.extra, a)
    }

    /// Pasted rich text may carry a value Horizon didn't write: it is ignored,
    /// never a crash, and the text still comes through.
    func testMalformedExtraValueIsIgnored() {
        for bad: Any in ["not json", "[1,2]", "{}", NSNumber(value: 3)] {
            let attr = NSAttributedString(string: "pasted", attributes: [.horizonRunExtra: bad])
            let runs = RichTextConverter.runs(from: attr)
            XCTAssertEqual(runs.map(\.text), ["pasted"])
            XCTAssertTrue(runs[0].extra.isEmpty, "\(bad)")
        }
    }

    /// Typing after a linked run must not extend the link; the run itself keeps it.
    @MainActor
    func testTypingAfterARunWithExtrasDoesNotInheritThem() throws {
        let runs = try linkedRuns()
        let coordinator = RichTextCoordinator(runs: .constant(runs),
                                              config: RichTextConfig(), onPlainChange: { _, _ in })
        let tv = UITextView()
        tv.delegate = coordinator
        coordinator.textView = tv
        coordinator.setRuns(runs)
        tv.selectedRange = NSRange(location: tv.textStorage.length, length: 0)
        coordinator.textViewDidChangeSelection(tv)
        XCTAssertNil(tv.typingAttributes[.horizonRunExtra])
        XCTAssertNotNil(tv.typingAttributes[.font], "the rest of the typing attributes stay")
        tv.insertText(" today")
        let back = RichTextConverter.runs(from: tv.textStorage, baseColor: RichTextConfig().baseColor)
        XCTAssertEqual(back.first { $0.text == "the club level" }?.extra, runs[1].extra)
        let typed = try XCTUnwrap(back.first { $0.text.contains("today") })
        XCTAssertEqual(typed.text, " today")
        XCTAssertTrue(typed.extra.isEmpty)
    }

    // MARK: H3 — whole-row writes never carry notes_content

    func testTripUpsertPayloadOmitsNotesAndTimestamps() throws {
        let trips = try decoder().decode([Trip].self, from: Data(
            "[\(Self.tripJSON(id: "AAAAAAAA-0000-0000-0000-000000000003", notes: Self.carouselNotes))]".utf8))
        var trip = try XCTUnwrap(trips.first)
        trip.name = "Disneyland Dec"
        trip.archived.toggle()
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(trip)) as? [String: Any])
        XCTAssertNil(payload["notes_content"])
        XCTAssertNil(payload["updated_at"])
        XCTAssertEqual(payload["name"] as? String, "Disneyland Dec")
        // A freshly created trip (createTrip / duplicate) doesn't send it either.
        let fresh = Trip(familyID: UUID(), name: "New")
        let freshPayload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(fresh)) as? [String: Any])
        XCTAssertNil(freshPayload["notes_content"])
    }
}

/// H2: the notes save is conditional on `updated_at` and never overwrites newer notes.
@MainActor
final class TripNotesSaveTests: XCTestCase {
    private let tripID = UUID()

    /// An in-memory fam_trips row with the trigger's behaviour: every write moves updated_at.
    @MainActor private final class FakeRow {
        var notes: [ContentBlock]?
        var token: String
        var canWrite = true
        var writes = 0
        var bump = 0
        var unreadable = false
        init(notes: [ContentBlock]?, token: String) { self.notes = notes; self.token = token }
        func touch() { bump += 1; token = "t\(bump + 100)" }
    }

    private func store(_ row: FakeRow) -> TripsStore {
        let s = TripsStore()
        s.notesIO = TripNotesIO(
            write: { _, blocks, token in
                guard row.canWrite, token == row.token else { return nil }
                row.notes = blocks; row.writes += 1; row.touch(); return row.token
            },
            read: { _ in TripNotesServerCopy(notes: row.notes, unreadable: row.unreadable, token: row.token) }
        )
        return s
    }

    private func block(_ text: String) -> ContentBlock {
        var b = ContentBlock(type: .text); b.text = text; return b
    }

    func testSavesWhenUnchanged() async {
        let base = [block("a")]
        let row = FakeRow(notes: base, token: "t1")
        let result = await store(row).saveTripNotes(tripID: tripID, blocks: [block("b")], base: base, token: "t1")
        guard case .saved(let token) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(token, row.token)
        XCTAssertEqual(row.notes?.first?.text, "b")
        XCTAssertEqual(row.writes, 1)
    }

    func testOtherColumnChangedRebasesAndSaves() async {
        let base = [block("a")]
        let row = FakeRow(notes: base, token: "t1")
        row.touch()   // e.g. cover focus / start time / archived saved since load
        let result = await store(row).saveTripNotes(tripID: tripID, blocks: [block("b")], base: base, token: "t1")
        guard case .saved = result else { return XCTFail("\(result)") }
        XCTAssertEqual(row.notes?.first?.text, "b")
    }

    func testNewerNotesAreNeverOverwritten() async {
        let base = [block("a")]
        let theirs = [block("from Carousel")]
        let row = FakeRow(notes: theirs, token: "t9")
        let s = store(row)
        let result = await s.saveTripNotes(tripID: tripID, blocks: [block("mine")], base: base, token: "t1")
        guard case let .conflict(got, token) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(got, theirs)
        XCTAssertEqual(token, "t9")
        XCTAssertEqual(row.notes, theirs)
        XCTAssertEqual(row.writes, 0)
        // Resolving with "keep both" and saving on the new token goes through.
        let merged = TripNotesSync.keepingBoth(theirs: got, mine: [block("mine")])
        let second = await s.saveTripNotes(tripID: tripID, blocks: merged, base: got, token: token)
        guard case .saved = second else { return XCTFail("\(second)") }
        XCTAssertEqual(row.notes?.compactMap(\.text), ["from Carousel", "mine"])
    }

    func testRefusedWriteFailsWithoutLooping() async {
        let base = [block("a")]
        let row = FakeRow(notes: base, token: "t1")
        row.canWrite = false
        let s = store(row)
        let result = await s.saveTripNotes(tripID: tripID, blocks: [block("b")], base: base, token: "t1")
        guard case .failed = result else { return XCTFail("\(result)") }
        XCTAssertEqual(row.notes, base)
        XCTAssertNotNil(s.errorMessage)
    }

    func testNilAndEmptyNotesAreTheSameBase() async {
        let row = FakeRow(notes: nil, token: "t1")
        let result = await store(row).saveTripNotes(tripID: tripID, blocks: [block("first")], base: [], token: "t1")
        guard case .saved = result else { return XCTFail("\(result)") }
    }

    func testKeepingBothSkipsSharedBlocksAndFixesClashingIDs() {
        let shared = block("same")
        var clash = block("new"); clash.id = shared.id      // new content, clashing id
        let merged = TripNotesSync.keepingBoth(theirs: [shared], mine: [shared, clash])
        XCTAssertEqual(merged.compactMap(\.text), ["same", "new"])
        XCTAssertEqual(Set(merged.map(\.id)).count, 2)
    }

    /// horizon#12: "keep both" compared ignoring ids, so her own blank lines (equal
    /// in content to any blank line of theirs) were dropped, and a line she typed
    /// that happened to match one of theirs vanished.
    func testKeepingBothKeepsHerBlankLinesAndEqualLinesInOrder() {
        let shared = block("Day 1"), theirBlank = block(""), theirs3 = block("Hotel")
        let myBlank = block(""), myHotel = block("Hotel"), mine3 = block("Day 2")
        let theirs = [shared, theirBlank, theirs3]
        let merged = TripNotesSync.keepingBoth(theirs: theirs, mine: [shared, myBlank, myHotel, mine3])
        XCTAssertEqual(merged.map(\.id), theirs.map(\.id) + [myBlank.id, myHotel.id, mine3.id])
    }

    /// A Carousel block whose `text` disagrees with its runs reaches "keep both"
    /// raw on their side and reconciled on hers (the editor cleans it); it is the
    /// same block and must not be appended a second time.
    func testKeepingBothRecognisesAnUnreconciledBlockOfTheirs() {
        var raw = ContentBlock(type: .text)
        raw.runs = [RichRun(text: "Pack the")]
        raw.text = "Pack the sunscreen"
        let merged = TripNotesSync.keepingBoth(theirs: [raw], mine: BlockDocumentEditor.cleaned([raw]))
        XCTAssertEqual(merged, [raw])
    }

    // MARK: horizon#12 — unsaved edits outlive the editor

    func testDraftsKeepOnlyUnsavedEditsPerTrip() {
        let other = UUID()
        let base = [block("a")]
        var drafts = TripNotesDrafts()
        drafts.update(tripID, blocks: base, base: base, token: "t1")
        XCTAssertNil(drafts.draft(for: tripID), "opening and changing nothing keeps no draft")
        drafts.update(tripID, blocks: [block("b")], base: base, token: "t1")
        drafts.update(other, blocks: [block("c")], base: nil, token: "t5")
        XCTAssertEqual(drafts.draft(for: tripID)?.blocks.compactMap(\.text), ["b"])
        XCTAssertEqual(drafts.draft(for: tripID)?.base, base)
        XCTAssertEqual(drafts.draft(for: tripID)?.token, "t1")
        drafts.update(tripID, blocks: base, base: base, token: "t1")
        XCTAssertNil(drafts.draft(for: tripID), "typed back to the base: nothing to keep")
        drafts.clear(other)
        XCTAssertNil(drafts.draft(for: other))
    }

    /// A draft restored after the editor was torn down saves through the same
    /// guard: if the notes moved meanwhile, she gets the conflict, not an overwrite.
    func testRestoredDraftStillMeetsTheSaveGuard() async {
        let base = [block("a")]
        let row = FakeRow(notes: base, token: "t1")
        let s = store(row)
        s.notesDrafts.update(tripID, blocks: [block("typed before the remount")], base: base, token: "t1")
        row.notes = [block("from Carousel")]; row.touch()
        let d = s.notesDrafts.draft(for: tripID)!
        let result = await s.saveTripNotes(tripID: tripID, blocks: d.blocks, base: d.base, token: d.token)
        guard case .conflict = result else { return XCTFail("\(result)") }
        XCTAssertEqual(row.writes, 0)
        XCTAssertNotNil(s.notesDrafts.draft(for: tripID), "a conflict keeps the draft")
    }
    func testKeepingBothReIdsClashingChildren() throws {
        let theirsJSON = """
        [{"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E20","type":"toggle","text":"A",
          "children":[{"id":"kid","type":"text","text":"x"}]}]
        """
        let mineJSON = """
        [{"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E21","type":"toggle","text":"B",
          "children":[{"id":"kid","type":"text","text":"y"}]}]
        """
        let theirs = try JSONDecoder().decode([ContentBlock].self, from: Data(theirsJSON.utf8))
        let mine = try JSONDecoder().decode([ContentBlock].self, from: Data(mineJSON.utf8))
        let merged = TripNotesSync.keepingBoth(theirs: theirs, mine: mine)
        XCTAssertEqual(merged.count, 2)
        let all = merged.flatMap(\.storedIDs)
        XCTAssertEqual(Set(all).count, all.count, "every id, nested ones included, is unique")
        XCTAssertEqual(merged[0], theirs[0])
    }

    /// The conflict alert's buttons call this with the payload the alert captured
    /// (`presenting:`), not with view state that the dismissal already cleared.
    func testResolveUsesTheAlertPayload() {
        let theirs = [block("from Carousel")]
        let mine = [block("mine")]
        let both = TripNotesSync.resolve(theirs: theirs, token: "t9", keepBoth: true, mine: mine)
        XCTAssertEqual(both.blocks.compactMap(\.text), ["from Carousel", "mine"])
        XCTAssertEqual(both.base, theirs)
        XCTAssertEqual(both.token, "t9")
        let theirsOnly = TripNotesSync.resolve(theirs: theirs, token: "t9", keepBoth: false, mine: mine)
        XCTAssertEqual(theirsOnly.blocks, theirs)
        XCTAssertEqual(theirsOnly.base, theirs)
        XCTAssertEqual(theirsOnly.token, "t9")
    }

    func testUnreadableServerNotesAreNeverOverwritten() async {
        let row = FakeRow(notes: nil, token: "t1")
        row.unreadable = true
        let s = store(row)
        // base nil (the editor never saw readable notes): the save checks first.
        let result = await s.saveTripNotes(tripID: tripID, blocks: [block("mine")], base: nil, token: "t1")
        XCTAssertEqual(result, .failed(TripNotesSync.unreadableMessage))
        XCTAssertEqual(row.writes, 0)
        // Even with a base, a row that turns out unreadable on the re-check isn't written.
        row.touch()
        let second = await s.saveTripNotes(tripID: tripID, blocks: [block("mine")], base: [], token: "t1")
        XCTAssertEqual(second, .failed(TripNotesSync.unreadableMessage))
        XCTAssertEqual(row.writes, 0)
    }

    func testConflictAndSaveWriteServerCopyIntoTheStore() async {
        let row = FakeRow(notes: [block("from Carousel")], token: "t9")
        let s = store(row)
        s.trips = [Trip(id: tripID, familyID: UUID(), name: "Disneyland")]
        let result = await s.saveTripNotes(tripID: tripID, blocks: [block("mine")], base: [block("a")], token: "t1")
        guard case .conflict = result else { return XCTFail("\(result)") }
        XCTAssertEqual(s.trips[0].notesContent?.compactMap(\.text), ["from Carousel"])
        XCTAssertEqual(s.trips[0].updatedAtToken, "t9")
        let saved = await s.saveTripNotes(tripID: tripID, blocks: [block("mine")], base: row.notes, token: "t9")
        guard case .saved(let token) = saved else { return XCTFail("\(saved)") }
        XCTAssertEqual(s.trips[0].notesContent?.compactMap(\.text), ["mine"])
        XCTAssertEqual(s.trips[0].updatedAtToken, token)
    }

    func testRefreshSeedsTheStoreAndFailsLoudly() async throws {
        let row = FakeRow(notes: [block("fresh")], token: "t5")
        let s = store(row)
        var cached = Trip(id: tripID, familyID: UUID(), name: "Disneyland")
        cached.notesContent = [block("stale")]; cached.updatedAtToken = "t1"
        s.trips = [cached]
        let copy = try await s.refreshTripNotes(tripID: tripID)
        XCTAssertEqual(copy.token, "t5")
        XCTAssertEqual(s.trips[0].notesContent?.compactMap(\.text), ["fresh"])
        XCTAssertEqual(s.trips[0].updatedAtToken, "t5")

        let gone = TripsStore()
        gone.notesIO = TripNotesIO(write: { _, _, _ in nil }, read: { _ in nil })
        do { _ = try await gone.refreshTripNotes(tripID: tripID); XCTFail("should throw") }
        catch { XCTAssertTrue(error is TripNotesLoadError) }
    }
}

/// #11 follow-up: the editor's `.task` re-runs on every reappear (tab switch,
/// a cover closing). Only the first successful load may seed it.
final class TripNotesLoadGateTests: XCTestCase {
    func testSeedsOnceThenNeverReloads() {
        var gate = TripNotesLoadGate()
        let first = gate.begin()
        XCTAssertNotNil(first)
        XCTAssertEqual(gate.finish(first!, succeeded: true), .seed)
        // Coming back to the tab: no load, so unsaved typing stays.
        XCTAssertNil(gate.begin())
        XCTAssertTrue(gate.seeded)
    }

    func testCancelledLoadIsNotAnErrorAndRetriesOnNextAppear() {
        var gate = TripNotesLoadGate()
        let first = gate.begin()!
        XCTAssertEqual(gate.finish(first, succeeded: false, cancelled: true), .ignore)
        let again = gate.begin()
        XCTAssertNotNil(again)
        XCTAssertEqual(gate.finish(again!, succeeded: true), .seed)
    }

    func testFailureShowsErrorAndTryAgainStillLoads() {
        var gate = TripNotesLoadGate()
        let first = gate.begin()!
        XCTAssertEqual(gate.finish(first, succeeded: false), .showError)
        let retry = gate.begin()
        XCTAssertNotNil(retry)
        XCTAssertEqual(gate.finish(retry!, succeeded: true), .seed)
    }

    func testSupersededAndLateResultsNeverReseed() {
        var gate = TripNotesLoadGate()
        let tryAgain = gate.begin()!          // Try Again, then she leaves and comes back
        let onAppear = gate.begin()!
        XCTAssertEqual(gate.finish(tryAgain, succeeded: true), .ignore, "an older load is superseded")
        XCTAssertEqual(gate.finish(tryAgain, succeeded: false), .ignore)
        XCTAssertEqual(gate.finish(onAppear, succeeded: true), .seed)
        // A result arriving after the seed (any load) is dropped.
        XCTAssertEqual(gate.finish(onAppear, succeeded: true), .ignore)
        XCTAssertEqual(gate.finish(onAppear, succeeded: false), .ignore)
    }

    func testCancellationErrorsAreRecognised() {
        XCTAssertTrue(TripNotesLoadGate.isCancellation(CancellationError()))
        XCTAssertTrue(TripNotesLoadGate.isCancellation(URLError(.cancelled)))
        XCTAssertTrue(TripNotesLoadGate.isCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        XCTAssertFalse(TripNotesLoadGate.isCancellation(URLError(.notConnectedToInternet)))
        XCTAssertFalse(TripNotesLoadGate.isCancellation(TripNotesLoadError()))
    }
}
