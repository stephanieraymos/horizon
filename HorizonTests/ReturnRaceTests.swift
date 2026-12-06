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

    // MARK: - Hosting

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
