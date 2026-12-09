import XCTest
import SwiftUI
import UIKit
@testable import Horizon

/// Return in a block, then more keystrokes into the same text view before SwiftUI
/// has necessarily called updateUIView.
@MainActor
final class ReturnRaceTests: XCTestCase {

    @Observable @MainActor
    final class Doc { var blocks: [ContentBlock] = [] }

    private struct ObservableHost: View {
        @Bindable var doc: Doc
        var body: some View { BlockDocumentEditor(blocks: $doc.blocks) }
    }

    private final class BindingBox { var binding: Binding<[ContentBlock]>? }

    private struct StateHost: View {
        @State var blocks: [ContentBlock]
        let box: BindingBox
        var body: some View {
            box.binding = $blocks
            return BlockDocumentEditor(blocks: $blocks)
        }
    }

    private enum Pacing {
        /// No run-loop pass between keystrokes.
        case sameTurn
        /// One run-loop pass, no wait.
        case oneTurn
        /// Time for SwiftUI to update between keystrokes.
        case settled
    }

    private static func seed() -> [ContentBlock] {
        var b = ContentBlock(type: .text)
        b.runs = [RichRun(text: "Ask about ", bold: true), RichRun(text: "the club level soon")]
        b.text = "Ask about the club level soon"
        return [b]
    }

    func testReturnThenTypeSameTurnWithObservableModel() throws {
        let doc = Doc()
        doc.blocks = Self.seed()
        try typeAfterReturn(in: ObservableHost(doc: doc), read: { doc.blocks }, pacing: .sameTurn)
    }

    func testReturnThenTypeSameTurnWithState() throws {
        try typeAfterReturnWithState(pacing: .sameTurn)
    }

    func testReturnThenTypeOneTurnApart() throws {
        try typeAfterReturnWithState(pacing: .oneTurn)
    }

    func testReturnThenTypePaced() throws {
        try typeAfterReturnWithState(pacing: .settled)
    }

    private func typeAfterReturnWithState(pacing: Pacing) throws {
        let box = BindingBox()
        try typeAfterReturn(in: StateHost(blocks: Self.seed(), box: box),
                            read: { box.binding?.wrappedValue ?? [] }, pacing: pacing)
    }

    private func typeAfterReturn(in host: some View, read: () -> [ContentBlock],
                                 pacing: Pacing) throws {
        let window = try show(host)
        defer { window.isHidden = true }
        let tv = try XCTUnwrap(textView("Ask about the club level soon", in: window))
        tv.becomeFirstResponder()
        settle(window)
        tv.selectedRange = NSRange(location: 18, length: 0)   // after "the club"
        for key in ["\n", "d", "l", "e"] {
            tv.insertText(key)
            switch pacing {
            case .sameTurn: break
            case .oneTurn: RunLoop.main.run(until: Date())
            case .settled: settle(window)
            }
        }
        settle(window)
        let blocks = read()
        XCTAssertEqual(blocks.count, 2)
        for b in blocks {
            XCTAssertEqual(b.text ?? "", (b.runs ?? []).plainText)
        }
        XCTAssertEqual(blocks.map { $0.text ?? "" }.joined(), "Ask about the clubdle level soon",
                       "blocks: \(blocks.map { $0.text ?? "" })")
    }

    /// After Return, typing into the NEW block (its coordinator was just seeded)
    /// must land where typed: a late echo of the seeded value is not a reset.
    func testReturnThenTypeIntoTheNewBlock() throws {
        let box = BindingBox()
        let window = try show(StateHost(blocks: Self.seed(), box: box))
        defer { window.isHidden = true }
        let read = { box.binding?.wrappedValue ?? [] }
        let tv = try XCTUnwrap(textView("Ask about the club level soon", in: window))
        tv.becomeFirstResponder()
        settle(window)
        tv.selectedRange = NSRange(location: 18, length: 0)   // after "the club"
        tv.insertText("\n")
        settle(window)
        let split = read()
        XCTAssertEqual(split.count, 2)
        let head = split.first?.text ?? "", tail = split.last?.text ?? ""
        XCTAssertEqual(head + tail, "Ask about the club level soon")

        let newTV = try XCTUnwrap(textView(tail, in: window, excluding: tv))
        newTV.becomeFirstResponder()
        settle(window)
        newTV.selectedRange = NSRange(location: 0, length: 0)
        for key in ["d", "l", "e"] {
            newTV.insertText(key)
            RunLoop.main.run(until: Date())
        }
        settle(window)
        let blocks = read()
        XCTAssertEqual(blocks.map { $0.text ?? "" }, [head, "dle" + tail])
        for b in blocks {
            XCTAssertEqual(b.text ?? "", (b.runs ?? []).plainText)
        }
        XCTAssertEqual(newTV.text, "dle" + tail)
        XCTAssertEqual(newTV.selectedRange, NSRange(location: 3, length: 0))
    }

    /// horizon#15: keys go to whatever is first responder. Within a couple of
    /// main-queue turns of Return (well inside one frame, before her next key),
    /// that must be the NEW block, so what she types next lands there.
    func testFocusMovesToTheNewBlockRightAfterReturn() throws {
        let box = BindingBox()
        let window = try show(StateHost(blocks: Self.seed(), box: box))
        defer { window.isHidden = true }
        let read = { box.binding?.wrappedValue ?? [] }
        let tv = try XCTUnwrap(textView("Ask about the club level soon", in: window))
        tv.becomeFirstResponder()
        settle(window)
        tv.selectedRange = NSRange(location: 18, length: 0)   // after "the club"
        tv.insertText("\n")
        // No 0.3 s settle: a few short turns, the gap between two fast keys.
        for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
        let responder = try XCTUnwrap(firstResponderTextView(in: window), "no text view has focus")
        XCTAssertFalse(responder === tv, "focus is still in the block she pressed Return in")
        for key in ["d", "l", "e"] {
            (firstResponderTextView(in: window) ?? responder).insertText(key)
            RunLoop.main.run(until: Date())
        }
        settle(window)
        let blocks = read()
        XCTAssertEqual(blocks.map { $0.text ?? "" }, ["Ask about the club", "dle level soon"],
                       "blocks: \(blocks.map { $0.text ?? "" })")
        for b in blocks { XCTAssertEqual(b.text ?? "", (b.runs ?? []).plainText) }
    }

    func testAFocusClaimStopsOnceFocusTakesAndAlwaysClears() {
        var claims = 0, cleared = 0, focused = false
        FocusClaim.run(attemptsLeft: 8, isRequested: { true },
                       claim: { claims += 1; if claims == 3 { focused = true } },
                       hasFocus: { focused }, clear: { cleared += 1 })
        for _ in 0..<12 { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
        XCTAssertEqual(claims, 3)
        XCTAssertEqual(cleared, 1)

        claims = 0; cleared = 0
        FocusClaim.run(attemptsLeft: 4, isRequested: { true }, claim: { claims += 1 },
                       hasFocus: { false }, clear: { cleared += 1 })
        for _ in 0..<12 { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
        XCTAssertEqual(claims, 4, "bounded: never latches")
        XCTAssertEqual(cleared, 1)

        claims = 0; cleared = 0
        FocusClaim.run(attemptsLeft: 8, isRequested: { false }, claim: { claims += 1 },
                       hasFocus: { false }, clear: { cleared += 1 })
        XCTAssertEqual(claims, 0, "a request that moved on is left alone")
        XCTAssertEqual(cleared, 0)
    }

    // MARK: - Hosting

    private func firstResponderTextView(in view: UIView) -> UITextView? {
        if let tv = view as? UITextView, tv.isFirstResponder { return tv }
        return view.subviews.lazy.compactMap { self.firstResponderTextView(in: $0) }.first
    }

    private func show(_ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        settle(window)
        return window
    }

    private func settle(_ window: UIWindow) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        window.layoutIfNeeded()
    }

    private func textView(_ text: String, in view: UIView, excluding: UITextView? = nil) -> UITextView? {
        if let tv = view as? UITextView, tv !== excluding, tv.text == text { return tv }
        return view.subviews.lazy.compactMap { self.textView(text, in: $0, excluding: excluding) }.first
    }
}
