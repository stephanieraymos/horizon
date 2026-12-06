import XCTest
import SwiftUI
import UIKit
@testable import Horizon

/// horizon#11: `syncFromModel` skips echoes of values the coordinator pushed (a
/// reset to one clamps the caret) and applies real external changes.
@MainActor
final class RichTextSyncTests: XCTestCase {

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
        coordinator.textView = tv
    }

    override func tearDown() {
        coordinator = nil
        tv = nil
        super.tearDown()
    }

    /// Inserts at the caret and reports the edit, as UIKit does for a keystroke.
    private func type(_ s: String) {
        let loc = tv.selectedRange.location
        tv.textStorage.replaceCharacters(in: NSRange(location: loc, length: 0),
                                         with: NSAttributedString(string: s, attributes: tv.typingAttributes))
        tv.selectedRange = NSRange(location: loc + s.utf16.count, length: 0)
        coordinator.textViewDidChange(tv)
    }

    private func deleteBackward() {
        let loc = tv.selectedRange.location
        tv.textStorage.replaceCharacters(in: NSRange(location: loc - 1, length: 1), with: "")
        tv.selectedRange = NSRange(location: loc - 1, length: 0)
        coordinator.textViewDidChange(tv)
    }

    private func start(_ text: String) {
        model = text.isEmpty ? [] : [RichRun(text: text)]
        coordinator.seed(model)
        tv.selectedRange = NSRange(location: tv.textStorage.length, length: 0)
    }

    private func assertShown(_ text: String, caret: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(tv.text, text, file: file, line: line)
        XCTAssertEqual(tv.selectedRange, NSRange(location: caret, length: 0), file: file, line: line)
    }

    func testEchoOfAnEarlierPushKeepsTheStorageAndCaret() {
        start("")
        type("A"); let a = model
        type("B")
        coordinator.syncFromModel(a)
        assertShown("AB", caret: 2)
    }

    func testEchoOfTheLatestPushChangesNothing() {
        start("")
        type("A")
        type("B"); let ab = model
        tv.selectedRange = NSRange(location: 1, length: 0)
        coordinator.syncFromModel(ab)
        assertShown("AB", caret: 1)
    }

    func testExternalChangeReplacesTheStorageAndItsEchoIsANoOp() {
        start("")
        type("A")
        let x = [RichRun(text: "Xylophone")]
        coordinator.syncFromModel(x)
        XCTAssertEqual(tv.text, "Xylophone")
        tv.selectedRange = NSRange(location: 3, length: 0)
        coordinator.syncFromModel(x)
        assertShown("Xylophone", caret: 3)
    }

    func testEchoOfAnExternalChangeAfterTypingIsSkipped() {
        start("")
        let x = [RichRun(text: "X")]
        coordinator.syncFromModel(x)
        XCTAssertEqual(tv.text, "X")
        tv.selectedRange = NSRange(location: 1, length: 0)
        type("!")
        coordinator.syncFromModel(x)   // late echo of the delivered baseline
        assertShown("X!", caret: 2)
    }

    func testStylingOnlyExternalChangeKeepsTheSelection() {
        start("hello")
        tv.selectedRange = NSRange(location: 1, length: 3)
        coordinator.syncFromModel([RichRun(text: "hello", bold: true)])
        XCTAssertEqual(tv.text, "hello")
        XCTAssertEqual(RichTextConverter.runs(from: tv.textStorage, baseColor: RichTextConfig().baseColor),
                       [RichRun(text: "hello", bold: true)])
        XCTAssertEqual(tv.selectedRange, NSRange(location: 1, length: 3))
    }

    func testTypeDeleteEchoesInOrderKeepTheStorageStable() {
        start("")
        type("A"); let a = model
        type("B"); let ab = model
        deleteBackward()
        XCTAssertEqual(model, a)
        for echo in [a, ab, a] {
            coordinator.syncFromModel(echo)
            assertShown("A", caret: 1)
        }
    }

    func testBaselineEchoIsSkippedAfterMoreThanSixteenPushes() {
        start("T")
        let t = model
        for _ in 0..<20 { type("x") }
        coordinator.syncFromModel(t)
        assertShown("T" + String(repeating: "x", count: 20), caret: 21)
    }

    /// The new-block case: a fresh coordinator seeded with T, one keystroke, then
    /// SwiftUI hands back T.
    func testSeededValueEchoIsSkippedAfterTheFirstKeystroke() {
        start("Tail")
        let t = model
        type("x")
        coordinator.syncFromModel(t)
        assertShown("Tailx", caret: 5)
    }
}
