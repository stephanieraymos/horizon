import XCTest
@testable import Horizon

/// horizon#11: Return, markdown shortcuts and slash conversion keep a block's
/// runs (Carousel's links/strike/code live in `RichRun.extra`).
final class BlockSmartEditTests: XCTestCase {

    private func linked(_ text: String) -> RichRun {
        var r = RichRun(text: text)
        r.extra["link"] = .string("https://example.com")
        return r
    }

    /// "Ask " bold, "club level" linked, " soon" plain.
    private var carouselRuns: [RichRun] {
        [RichRun(text: "Ask ", bold: true), linked("club level"), RichRun(text: " soon")]
    }

    private func block(_ type: ContentBlockType, _ runs: [RichRun]) -> ContentBlock {
        var b = ContentBlock(type: type)
        BlockSmartEdit.setRuns(runs, on: &b)
        return b
    }

    /// Simulates typing Return at `offset` (UTF-16) into a block holding `runs`.
    private func pressReturn(_ b: ContentBlock, at offset: Int) -> BlockSmartEdit.ReturnResult {
        let old = b.runs ?? []
        let (head, tail) = old.split(atUTF16: offset)
        let typed = head + [RichRun(text: "\n")] + tail
        let nl = BlockSmartEdit.typedNewlineOffset(old: old.plainText, new: typed.plainText)
        XCTAssertEqual(nl, offset)
        return BlockSmartEdit.pressReturn(b, runs: typed, at: nl ?? offset)
    }

    private func splitParts(_ r: BlockSmartEdit.ReturnResult,
                            file: StaticString = #filePath, line: UInt = #line) -> (ContentBlock, ContentBlock)? {
        guard case let .split(b, n) = r else { XCTFail("expected a split", file: file, line: line); return nil }
        return (b, n)
    }

    // MARK: Slicing

    func testSplitInsideALinkedRunKeepsTheLinkOnBothHalves() {
        let (head, tail) = carouselRuns.split(atUTF16: 8)   // "Ask club| level soon"
        XCTAssertEqual(head.plainText, "Ask club")
        XCTAssertEqual(tail.plainText, " level soon")
        XCTAssertEqual(head[0].bold, true)
        XCTAssertEqual(head[1].extra["link"], .string("https://example.com"))
        XCTAssertEqual(tail[0].extra["link"], .string("https://example.com"))
        XCTAssertEqual(tail[1].extra, [:])
    }

    func testSplitCountsEmojiAsUTF16() {
        let runs = [RichRun(text: "👍🏽 hi", bold: true), linked("🇯🇵 go")]
        // "👍🏽" is 4 UTF-16 units, " hi" 3 → the linked run starts at 7; "🇯🇵" is 4.
        let (head, tail) = runs.split(atUTF16: 11)
        XCTAssertEqual(head.plainText, "👍🏽 hi🇯🇵")
        XCTAssertEqual(tail.plainText, " go")
        XCTAssertEqual(tail[0].extra["link"], .string("https://example.com"))
        XCTAssertEqual(head.last?.extra["link"], .string("https://example.com"))
    }

    // MARK: Return

    func testReturnAtTheEndKeepsEveryRun() throws {
        let b = block(.text, carouselRuns)
        let (kept, inserted) = try XCTUnwrap(splitParts(pressReturn(b, at: 19)))
        XCTAssertEqual(kept.runs, carouselRuns)
        XCTAssertEqual(kept.text, "Ask club level soon")
        XCTAssertNil(inserted.runs)
        XCTAssertNil(inserted.text)
        XCTAssertEqual(inserted.type, .text)
    }

    func testReturnInTheMiddleMovesTheTailRuns() throws {
        let b = block(.bullet, carouselRuns)
        let (kept, inserted) = try XCTUnwrap(splitParts(pressReturn(b, at: 4)))   // "Ask |club level soon"
        XCTAssertEqual(kept.runs, [RichRun(text: "Ask ", bold: true)])
        XCTAssertEqual(inserted.runs, [linked("club level"), RichRun(text: " soon")])
        XCTAssertEqual(inserted.text, "club level soon")
        XCTAssertEqual(inserted.type, .bullet, "a list continues")
    }

    func testReturnInsideALinkKeepsTheLinkOnBothBlocks() throws {
        let b = block(.text, carouselRuns)
        let (kept, inserted) = try XCTUnwrap(splitParts(pressReturn(b, at: 9)))   // "Ask club |level soon"
        XCTAssertEqual(kept.runs?.last?.text, "club ")
        XCTAssertEqual(kept.runs?.last?.extra["link"], .string("https://example.com"))
        XCTAssertEqual(inserted.runs?.first?.text, "level")
        XCTAssertEqual(inserted.runs?.first?.extra["link"], .string("https://example.com"))
    }

    func testReturnAfterAnEmoji() throws {
        let b = block(.text, [linked("🏰 castle")])
        let (kept, inserted) = try XCTUnwrap(splitParts(pressReturn(b, at: 2)))   // "🏰| castle"
        XCTAssertEqual(kept.runs, [linked("🏰")])
        XCTAssertEqual(inserted.runs, [linked(" castle")])
    }

    func testReturnOnAnEmptyListItemEndsTheList() {
        let b = block(.todo, [])
        guard case let .exitList(out) = BlockSmartEdit.pressReturn(b, runs: [RichRun(text: "\n")], at: 0) else {
            return XCTFail("expected exit")
        }
        XCTAssertEqual(out.type, .text)
        XCTAssertNil(out.runs)
        XCTAssertNil(out.text)
    }

    func testANewlineAlreadyInTheBlockDoesNotSplitIt() {
        // Carousel keeps line breaks inside a paragraph; typing elsewhere must not split there.
        XCTAssertNil(BlockSmartEdit.typedNewlineOffset(old: "line one\nline two", new: "line one\nline twos"))
        XCTAssertNil(BlockSmartEdit.typedNewlineOffset(old: "a\nb", new: "Xa\nb"))
        XCTAssertNil(BlockSmartEdit.typedNewlineOffset(old: "a\nb", new: "a\n"), "deleting is not Return")
        XCTAssertEqual(BlockSmartEdit.typedNewlineOffset(old: "a\nbc", new: "a\nb\nc"), 3)
        XCTAssertEqual(BlockSmartEdit.typedNewlineOffset(old: "😀ab", new: "😀a\nb"), 3)
    }

    // MARK: Markdown shortcuts

    func testMarkdownShortcutStripsTheMarkerFromTheRuns() {
        let typed = [RichRun(text: "- "), RichRun(text: "Ask ", bold: true), linked("club level")]
        let s = BlockSmartEdit.newShortcut(old: "-Ask club level", new: typed.plainText)
        XCTAssertEqual(s?.type, .bullet)
        let out = BlockSmartEdit.applyingShortcut(block(.text, typed), runs: typed, type: .bullet, strip: s?.strip ?? 0)
        XCTAssertEqual(out.type, .bullet)
        XCTAssertEqual(out.runs, [RichRun(text: "Ask ", bold: true), linked("club level")])
        XCTAssertEqual(out.text, "Ask club level")
    }

    func testMarkdownShortcutAlreadyInTheTextIsNotReapplied() {
        XCTAssertNil(BlockSmartEdit.newShortcut(old: "- from Carousel", new: "- from Carousel!"))
        XCTAssertEqual(BlockSmartEdit.newShortcut(old: "12.", new: "12. ")?.strip, 4)
        XCTAssertEqual(BlockSmartEdit.newShortcut(old: "#", new: "# ")?.type, .heading)
    }

    // MARK: Slash conversion

    func testConvertKeepsRunsWhenTheNewTypeHoldsText() {
        let runs = [RichRun(text: "/bullet "), RichRun(text: "Ask ", bold: true), linked("club")]
        let out = BlockSmartEdit.converted(block(.text, runs), runs: runs, to: .heading)
        XCTAssertEqual(out.type, .heading)
        XCTAssertEqual(out.runs, [RichRun(text: "Ask ", bold: true), linked("club")])
        XCTAssertEqual(out.text, "Ask club")

        let todo = BlockSmartEdit.converted(block(.text, [RichRun(text: "/todo")]), runs: [RichRun(text: "/todo")], to: .todo)
        XCTAssertNil(todo.runs)
        XCTAssertEqual(todo.checked, false)
    }

    func testConvertToANonTextTypeDropsTheText() {
        let runs = [RichRun(text: "/div")]
        let out = BlockSmartEdit.converted(block(.text, runs), runs: runs, to: .divider)
        XCTAssertEqual(out.type, .divider)
        XCTAssertNil(out.runs)
        XCTAssertNil(out.text)
    }

    // MARK: Unsaved changes

    func testOpeningNotesAndChangingNothingIsNotDirty() throws {
        let base = try JSONDecoder().decode([ContentBlock].self, from: Data(TripNotesCompatTests.carouselNotes.utf8))
        XCTAssertFalse(TripNotesSync.hasUnsavedChanges(blocks: base, base: base))
        XCTAssertFalse(TripNotesSync.hasUnsavedChanges(blocks: [], base: nil))
        // The editor adds an empty text block to empty notes; that isn't an edit.
        XCTAssertFalse(TripNotesSync.hasUnsavedChanges(blocks: [ContentBlock(type: .text)], base: nil))
        XCTAssertFalse(TripNotesSync.hasUnsavedChanges(blocks: base + [ContentBlock(type: .bullet)], base: base))
    }

    func testTypingOrStylingIsDirty() throws {
        let base = [block(.text, carouselRuns)]
        var typed = base
        BlockSmartEdit.setRuns(carouselRuns + [RichRun(text: "!")], on: &typed[0])
        XCTAssertTrue(TripNotesSync.hasUnsavedChanges(blocks: typed, base: base))

        var styled = base
        styled[0].runs?[2].italic = true
        XCTAssertTrue(TripNotesSync.hasUnsavedChanges(blocks: styled, base: base))
        XCTAssertTrue(TripNotesSync.hasUnsavedChanges(blocks: [], base: base), "deleting everything")
    }
}
