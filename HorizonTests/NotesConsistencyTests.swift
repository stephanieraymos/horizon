import XCTest
import SwiftUI
import UIKit
@testable import Horizon

/// horizon#13: a block's `text` and `runs` must never be saved disagreeing, and
/// the lost tail needs a block that already disagreed.
/// horizon#12: interior blank lines survive a save; editor follow-ups.
final class NotesConsistencyTests: XCTestCase {

    private func richBlock(_ type: ContentBlockType = .text, _ text: String) -> ContentBlock {
        var b = ContentBlock(type: type)
        BlockSmartEdit.setRuns(text.isEmpty ? [] : [RichRun(text: text)], on: &b)
        return b
    }

    private func isConsistent(_ b: ContentBlock) -> Bool {
        guard let runs = b.runs else { return true }
        return runs.plainText == (b.text ?? "")
    }

    // MARK: #13 — the lost tail

    /// The reproduction: a block whose `text` holds a tail its `runs` don't. The
    /// editor shows the runs, so the tail is invisible, and Return (which slices
    /// runs) rewrites `text` from them: the tail is gone. From a consistent
    /// block the same Return loses nothing.
    func testReturnOnAnInconsistentBlockDropsTheTailOnlyItsTextHeld() {
        var b = ContentBlock(type: .text)
        b.runs = [RichRun(text: "Pack the")]
        b.text = "Pack the sunscreen"

        XCTAssertEqual(BlockSmartEdit.editorRuns(b).plainText, "Pack the", "the tail was never on screen")
        guard case let .split(head, inserted) = BlockSmartEdit.pressReturn(b, runs: BlockSmartEdit.editorRuns(b), at: 8)
        else { return XCTFail("expected a split") }
        XCTAssertEqual(head.text, "Pack the")
        XCTAssertFalse(((head.text ?? "") + (inserted.text ?? "")).contains("sunscreen"),
                       "reproduced: the tail is lost")

        let ok = richBlock(.text, "Pack the sunscreen")
        guard case let .split(h2, i2) = BlockSmartEdit.pressReturn(ok, runs: BlockSmartEdit.editorRuns(ok), at: 8)
        else { return XCTFail("expected a split") }
        XCTAssertEqual(h2.text, "Pack the")
        XCTAssertEqual(i2.text, "sunscreen")
    }

    /// How a block came to disagree: Turn Into timeline keeps the runs, and the
    /// timeline TextField edited only `text`. Turned back into text, the stale
    /// runs were shown and what she typed was gone.
    func testPlainTextEditThenTurnBackIntoTextKeepsWhatWasTyped() {
        var old = richBlock(.text, "Pack")
        old.type = .timeline
        old.text = "Pack sunscreen"                 // the old TextField binding
        old.type = .text
        XCTAssertEqual(BlockSmartEdit.editorRuns(old).plainText, "Pack", "the bug the binding had")

        var b = richBlock(.text, "Pack")
        b.type = .timeline
        BlockSmartEdit.setPlainText("Pack sunscreen", on: &b)
        XCTAssertTrue(isConsistent(b))
        b.type = .text
        XCTAssertEqual(BlockSmartEdit.editorRuns(b).plainText, "Pack sunscreen")
    }

    func testSetPlainTextKeepsRunsThatStillMatch() {
        var b = richBlock(.image, "A caption")
        BlockSmartEdit.setPlainText("A caption", on: &b)
        XCTAssertEqual(b.runs, [RichRun(text: "A caption")])
    }

    // MARK: #13 — the choke point

    func testReconciledRichTextTakesTheRunsAsTheContent() {
        var b = ContentBlock(type: .bullet)
        b.runs = [RichRun(text: "Pack ", bold: true), RichRun(text: "the hat")]
        b.text = "Pack"
        let r = BlockSmartEdit.reconciled(b)
        XCTAssertEqual(r.text, "Pack the hat")
        XCTAssertEqual(r.runs, b.runs)

        var empty = ContentBlock(type: .text)
        empty.runs = []
        empty.text = "stale"
        let e = BlockSmartEdit.reconciled(empty)
        XCTAssertNil(e.runs)
        XCTAssertEqual(e.text, "stale", "no runs: the editor shows the text, so it stays")
    }

    func testReconciledPlainTextTypesDropRunsThatDisagree() {
        var b = ContentBlock(type: .timeline)
        b.runs = [RichRun(text: "Pack")]
        b.text = "Pack sunscreen"
        let r = BlockSmartEdit.reconciled(b)
        XCTAssertNil(r.runs)
        XCTAssertEqual(r.text, "Pack sunscreen")
    }

    func testReconciledLeavesConsistentAndUnsupportedBlocksAlone() throws {
        let carousel = try JSONDecoder().decode([ContentBlock].self,
                                                from: Data(TripNotesCompatTests.carouselNotes.utf8))
        XCTAssertEqual(carousel.map(BlockSmartEdit.reconciled), carousel)

        var odd = ContentBlock(type: .unsupported)
        odd.rawType = "quote"
        odd.runs = [RichRun(text: "a")]
        odd.text = "b"
        XCTAssertEqual(BlockSmartEdit.reconciled(odd), odd, "Carousel's block, Carousel's content")
    }

    func testEverySavedBlockIsConsistent() {
        var a = ContentBlock(type: .text); a.runs = [RichRun(text: "head")]; a.text = "head tail"
        var t = ContentBlock(type: .timeline); t.runs = [RichRun(text: "x")]; t.text = "y"
        let saved = BlockDocumentEditor.cleaned([a, t])
        XCTAssertEqual(saved.count, 2)
        XCTAssertTrue(saved.allSatisfy(isConsistent))
    }

    @MainActor
    func testTheStoreWritesConsistentBlocksEvenWhenHandedInconsistentOnes() async {
        @MainActor final class Box { var blocks: [ContentBlock]? }
        let box = Box()
        let store = TripsStore()
        store.notesIO = TripNotesIO(
            write: { _, blocks, _ in box.blocks = blocks; return "t2" },
            read: { _ in TripNotesServerCopy(notes: nil, unreadable: false, token: "t1") })
        var b = ContentBlock(type: .text); b.runs = [RichRun(text: "head")]; b.text = "head tail"
        let result = await store.saveTripNotes(tripID: UUID(), blocks: [b], base: nil, token: "t1")
        guard case .saved = result else { return XCTFail("\(result)") }
        XCTAssertEqual(box.blocks?.first?.text, "head")
        XCTAssertTrue(box.blocks?.allSatisfy(isConsistent) ?? false)
    }

    // MARK: #12 — blank lines

    func testInteriorBlankLinesSurviveAndTrailingOnesAreDropped() {
        let blocks = [richBlock(.text, "Day 1"), richBlock(.text, ""), richBlock(.text, "  "),
                      richBlock(.heading, "Day 2"), richBlock(.text, ""), richBlock(.bullet, "")]
        let saved = BlockDocumentEditor.cleaned(blocks)
        XCTAssertEqual(saved.map(\.id), blocks.prefix(4).map(\.id))
    }

    func testTrailingNonTextBlocksAreKept() {
        var divider = ContentBlock(type: .divider)
        divider.text = nil
        let blocks = [richBlock(.text, "a"), richBlock(.text, ""), divider]
        XCTAssertEqual(BlockDocumentEditor.cleaned(blocks).map(\.id), blocks.map(\.id))
    }

    func testAddingAnInteriorBlankLineIsAnEditButATrailingOneIsNot() {
        let base = [richBlock(.text, "a"), richBlock(.text, "b")]
        XCTAssertTrue(TripNotesSync.hasUnsavedChanges(blocks: [base[0], richBlock(.text, ""), base[1]], base: base))
        XCTAssertFalse(TripNotesSync.hasUnsavedChanges(blocks: base + [richBlock(.text, "")], base: base))
    }

    // MARK: #12 — runs Horizon couldn't decode

    private func blockWithUndecodableRuns() throws -> ContentBlock {
        let json = #"[{"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E30","type":"text","text":"Gate 4","runs":"not runs"}]"#
        return try XCTUnwrap(JSONDecoder().decode([ContentBlock].self, from: Data(json.utf8)).first)
    }

    func testUndecodableRunsRoundTripWhileTheBlockIsUntouched() throws {
        let b = try blockWithUndecodableRuns()
        XCTAssertEqual(b.extra["runs"], .string("not runs"))
        let saved = try XCTUnwrap(BlockDocumentEditor.cleaned([b]).first)
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any]
        XCTAssertEqual(obj?["runs"] as? String, "not runs")
        XCTAssertEqual(obj?["text"] as? String, "Gate 4")
    }

    func testEditingTheTextDropsUndecodableRuns() throws {
        var rich = try blockWithUndecodableRuns()
        BlockSmartEdit.setRuns([], on: &rich)                 // she cleared it
        var plain = try blockWithUndecodableRuns()
        BlockSmartEdit.setPlainText("Gate 5", on: &plain)
        for b in [rich, plain] {
            let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(b)) as? [String: Any]
            XCTAssertNil(obj?["runs"] as? String, "stale raw runs never saved beside edited text")
        }
    }

    // MARK: #12 — duplicate block ids (RichBlocks 3fcb9d7)

    func testDuplicateIDsAreMadeUniqueTheSameWayOnEveryRead() throws {
        let id = "6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E40"
        let row = TripNotesCompatTests.tripJSON(id: "6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4E41", notes: """
            [{"id":"\(id)","type":"text","text":"a"},{"id":"\(id)","type":"text","text":"b"},
             {"id":"\(id)","type":"text","text":"c"}]
            """)
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let first = try d.decode(Trip.self, from: Data(row.utf8)).notesContent ?? []
        let again = try d.decode(Trip.self, from: Data(row.utf8)).notesContent ?? []
        XCTAssertEqual(Set(first.map(\.id)).count, 3)
        XCTAssertEqual(first[0].id.uuidString, id, "the first copy keeps its id")
        XCTAssertEqual(first, again, "a fresh read equals the editor's base, so the save guard holds")
        XCTAssertEqual(first.map(\.text), ["a", "b", "c"])
    }

    // MARK: #12 — "Notes Can't Be Shown" retry

    func testReopenedGateLoadsAgain() {
        var gate = TripNotesLoadGate()
        let first = gate.begin()!
        XCTAssertEqual(gate.finish(first, succeeded: true), .seed)
        XCTAssertNil(gate.begin())
        gate.reopen()
        let again = gate.begin()
        XCTAssertNotNil(again)
        XCTAssertEqual(gate.finish(again!, succeeded: true), .seed)
    }
}

/// horizon#12: the text view side — echo skip, late writes, typing inside a link.
@MainActor
final class RichTextEditorFollowUpTests: XCTestCase {

    private var model: [RichRun] = []
    private var coordinator: RichTextCoordinator!
    private var tv: UITextView!

    override func setUp() {
        super.setUp()
        model = []
        coordinator = RichTextCoordinator(
            runs: Binding(get: { [unowned self] in model }, set: { [unowned self] in model = $0 }),
            config: RichTextConfig(), onPlainChange: { _, _ in })
        tv = UITextView()
        tv.delegate = coordinator
        coordinator.textView = tv
    }

    override func tearDown() {
        coordinator = nil
        tv = nil
        super.tearDown()
    }

    private func type(_ s: String) {
        let loc = tv.selectedRange.location
        tv.textStorage.replaceCharacters(in: NSRange(location: loc, length: 0),
                                         with: NSAttributedString(string: s, attributes: tv.typingAttributes))
        tv.selectedRange = NSRange(location: loc + s.utf16.count, length: 0)
        coordinator.textViewDidChange(tv)
    }

    private func shownRuns() -> [RichRun] {
        RichTextConverter.runs(from: tv.textStorage, baseColor: RichTextConfig().baseColor)
    }

    /// Return at the end of "A": pushes A\n, smart() turns it back into A, so the
    /// pending list is [A, A\n, A]. The update pass then delivers A; it is the
    /// latest value and must be applied, not taken for the stale baseline echo.
    func testValueEqualToTheLatestPushIsAppliedAfterReturnAtTheEnd() {
        model = [RichRun(text: "A")]
        coordinator.seed(model)
        tv.selectedRange = NSRange(location: 1, length: 0)
        coordinator.onPlainChange = { [unowned self] _, new in
            if new.hasSuffix("\n") { model = [RichRun(text: "A")] }
        }
        type("\n")
        XCTAssertEqual(tv.text, "A")
        // The storage drifts from the model (e.g. the config changed); the
        // delivery of the latest value must put it right.
        tv.textStorage.addAttribute(.font, value: UIFont.boldSystemFont(ofSize: 17),
                                    range: NSRange(location: 0, length: 1))
        coordinator.syncFromModel([RichRun(text: "A")])
        XCTAssertEqual(shownRuns(), [RichRun(text: "A")])
    }

    func testAnEarlierEchoIsStillSkipped() {
        coordinator.seed([])
        type("A"); let a = model
        type("B")
        coordinator.syncFromModel(a)
        XCTAssertEqual(tv.text, "AB")
    }

    /// A deleted row's text view must not write into the block now at its index.
    func testDetachedCoordinatorNeverWritesTheBinding() {
        coordinator.seed([])
        type("A")
        XCTAssertEqual(model.plainText, "A")
        // What `_RichTextEditor.dismantleUIView` does (the representable is private).
        tv.delegate = nil
        coordinator.detach()
        model = [RichRun(text: "another block")]
        tv.textStorage.replaceCharacters(in: NSRange(location: 1, length: 0), with: "Z")
        coordinator.textViewDidChange(tv)
        coordinator.handle(.bold, overrideRange: NSRange(location: 0, length: 1))
        XCTAssertEqual(model, [RichRun(text: "another block")])
        XCTAssertNil(tv.delegate)
    }

    /// Return then typing at once: the new block's becomeFirstResponder (inside a
    /// SwiftUI update) resigns this view, and UIKit flushes the queued keys into
    /// it while every binding read returns the snapshot taken when the pass began.
    /// The pass then delivers that snapshot; it must not reset the typed text.
    func testKeysTypedWhileTheBindingReadsAStaleSnapshotAreKept() {
        model = [RichRun(text: "soon")]
        coordinator.seed(model)
        tv.selectedRange = NSRange(location: 4, length: 0)
        type("s")
        let snapshot = model
        var written: [[RichRun]] = []
        coordinator.runs = Binding(get: { snapshot }, set: { written.append($0) })
        type("ec"); type("ond")
        XCTAssertEqual(written.last?.plainText, "soonsecond")
        coordinator.syncFromModel(snapshot)
        XCTAssertEqual(tv.text, "soonsecond")
        // The writes then land and the next pass delivers them: nothing moves.
        coordinator.syncFromModel(written.last!)
        XCTAssertEqual(tv.text, "soonsecond")
    }

    /// The row's runs binding writes the block ONCE. A second write re-read the
    /// stale block and put its old runs back beside the new text.
    func testRunsBindingWritesTextAndRunsTogetherFromAStaleBlock() {
        var stale = ContentBlock(type: .text)
        BlockSmartEdit.setRuns([RichRun(text: "soons")], on: &stale)
        var written: [ContentBlock] = []
        let binding = ContentBlockRow.runsBinding(
            Binding(get: { stale }, set: { written.append($0) }))
        binding.wrappedValue = [RichRun(text: "soonsecond")]
        XCTAssertEqual(written.count, 1)
        XCTAssertEqual(written.last?.runs?.plainText, "soonsecond")
        XCTAssertEqual(written.last?.text, "soonsecond")
    }

    private func linkedStart() -> [RichRun] {
        var link = RichRun(text: "club level")
        link.extra["link"] = .string("https://example.com")
        let runs = [RichRun(text: "Ask the "), link, RichRun(text: " soon")]
        model = runs
        coordinator.seed(runs)
        return runs
    }

    /// Typing inside a link keeps it one link (it used to split in two).
    func testTypingInsideALinkKeepsItOneLink() throws {
        let runs = linkedStart()
        let caret = "Ask the club".utf16.count
        tv.selectedRange = NSRange(location: caret, length: 0)
        // UIKit copies the attributes of the character before the caret.
        tv.typingAttributes = tv.textStorage.attributes(at: caret - 1, effectiveRange: nil)
        coordinator.textViewDidChangeSelection(tv)
        XCTAssertNotNil(tv.typingAttributes[.horizonRunExtra])
        type("house")
        let linked = shownRuns().filter { !$0.extra.isEmpty }
        XCTAssertEqual(linked.map(\.text), ["clubhouse level"])
        XCTAssertEqual(linked.first?.extra, runs[1].extra)
    }

    /// At either edge of the link, new words stay out of it.
    func testTypingAtALinkEdgeStaysOutOfIt() {
        _ = linkedStart()
        let end = "Ask the club level".utf16.count
        tv.selectedRange = NSRange(location: end, length: 0)
        tv.typingAttributes = tv.textStorage.attributes(at: end - 1, effectiveRange: nil)
        coordinator.textViewDidChangeSelection(tv)
        XCTAssertNil(tv.typingAttributes[.horizonRunExtra])
        XCTAssertFalse(RunExtraAttribute.isInsideRun(tv.textStorage, selection: NSRange(location: 8, length: 0)),
                       "the link's first character: the one before it is plain")
    }
}
