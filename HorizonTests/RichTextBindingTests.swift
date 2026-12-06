import XCTest
import SwiftUI
import UIKit
@testable import Horizon

/// horizon#11: a row's text view must write through its CURRENT binding, not the
/// index-based one captured when its coordinator was made.
@MainActor
final class RichTextBindingTests: XCTestCase {

    fileprivate struct Row: Identifiable { let id = UUID(); var runs: [RichRun] }

    @Observable @MainActor
    fileprivate final class Doc {
        var rows: [Row]
        init(_ texts: [String]) { rows = texts.map { Row(runs: [RichRun(text: $0)]) } }
        var texts: [String] { rows.map(\.runs.plainText) }
    }

    private struct Host: View {
        @Bindable var doc: Doc
        var body: some View {
            VStack {
                ForEach($doc.rows) { $row in
                    RichTextEditor(runs: $row.runs, placeholder: "", config: RichTextConfig(),
                                   blockID: row.id, focusRequest: .constant(nil),
                                   onPlainChange: { _, _ in })
                }
            }
        }
    }

    func testCoordinatorWritesThroughTheRepointedBinding() {
        var first = [RichRun(text: "first")], second = [RichRun(text: "second")]
        let coordinator = RichTextCoordinator(
            runs: Binding(get: { first }, set: { first = $0 }),
            config: RichTextConfig(), onPlainChange: { _, _ in })
        let tv = UITextView()
        coordinator.textView = tv
        coordinator.runs = Binding(get: { second }, set: { second = $0 })
        coordinator.setRuns(second)
        tv.text = "second!"
        coordinator.textViewDidChange(tv)
        XCTAssertEqual(first.plainText, "first")
        XCTAssertEqual(second.plainText, "second!")
    }

    func testTypingAfterAnInsertAboveWritesTheSameRow() throws {
        let doc = Doc(["alpha", "bravo"])
        let window = try show(Host(doc: doc))
        defer { window.isHidden = true }
        let bravo = try XCTUnwrap(textView("bravo", in: window))

        doc.rows.insert(Row(runs: [RichRun(text: "new")]), at: 0)
        settle(window)
        type("!", into: bravo)

        XCTAssertEqual(doc.texts, ["new", "alpha", "bravo!"])
    }

    func testTypingAfterADeleteAboveWritesTheSameRow() throws {
        let doc = Doc(["alpha", "bravo", "charlie"])
        let window = try show(Host(doc: doc))
        defer { window.isHidden = true }
        let bravo = try XCTUnwrap(textView("bravo", in: window))

        doc.rows.removeFirst()
        settle(window)
        type("!", into: bravo)

        XCTAssertEqual(doc.texts, ["bravo!", "charlie"])
    }

    // MARK: - Hosting

    private func show(_ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        settle(window)
        return window
    }

    private func settle(_ window: UIWindow) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        window.layoutIfNeeded()
    }

    private func textView(_ text: String, in view: UIView) -> UITextView? {
        if let tv = view as? UITextView, tv.text == text { return tv }
        return view.subviews.lazy.compactMap { self.textView(text, in: $0) }.first
    }

    private func type(_ s: String, into tv: UITextView) {
        tv.selectedRange = NSRange(location: tv.textStorage.length, length: 0)
        tv.insertText(s)
        tv.delegate?.textViewDidChange?(tv)
    }
}
