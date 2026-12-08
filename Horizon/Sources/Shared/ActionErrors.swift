import Foundation
import Observation
import UIKit

/// The one place a failed USER action reports to (horizon#2): a save, delete,
/// toggle or upload she tapped. Before this, the stores wrote `errorMessage` and
/// almost no screen read it, so a refused or offline write looked saved.
/// Background loads, refreshes and the trip-notes autosave stay silent on purpose.
///
/// Same contract as Orbit's `TaskStore.attempt` / `reportActionFailure`
/// ("Couldn't <action>. <reason>", cancellation ignored), with one difference in
/// how it is shown: Orbit stacks SwiftUI alert hosts because an app-root
/// `.alert` raised while a sheet is up DISMISSES that sheet (measured in Orbit on
/// iOS 26.5). Horizon has ~60 sheets, most of them editors, so instead of a host
/// on each one the alert is shown in its own overlay window (`ActionErrorWindow`),
/// which no sheet presenting or dismissing can take down.
@Observable
@MainActor
final class ActionErrors {
    static let shared = ActionErrors()

    /// The message on screen (or last shown). Tests read it.
    private(set) var message: String?

    /// How a message reaches the screen. Tests replace it.
    @ObservationIgnored var presenter: @MainActor (String) -> Void = ActionErrors.presentAlert

    /// "Couldn't \(action). \(reason)". A cancelled task (a view going away
    /// mid-request) is not a failure and shows nothing.
    func report(_ action: String, _ error: Error) {
        guard !Self.isCancellation(error) else { return }
        show("Couldn't \(action). \(error.localizedDescription)")
    }

    /// A refusal the store already worded (e.g. RLS returned no rows).
    func report(_ message: String) { show(message) }

    /// Runs a USER-INITIATED action and reports a failure instead of swallowing
    /// it. Returns nil when it failed, so an editor can stay open.
    @discardableResult
    func attempt<T>(_ action: String, _ operation: () async throws -> T) async -> T? {
        do { return try await operation() }
        catch { report(action, error); return nil }
    }

    func clear() { message = nil }

    private func show(_ text: String) {
        message = text
        presenter(text)
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError, url.code == .cancelled { return true }
        return false
    }

    private static func presentAlert(_ text: String) { ActionErrorWindow.shared.show(text) }
}

/// Shows action-error alerts in their OWN window above the app (windowLevel
/// `.alert`), never from the app's view-controller stack. Presenting from the
/// topmost sheet tied the alert to that sheet: almost every editor calls
/// `dismiss()` right after a failed save reports, and a presented controller
/// takes everything it presented down with it, so the alert flashed and vanished.
/// A separate window is untouched by any sheet coming or going.
///
/// One alert at a time; a second error while one is up is queued (an identical
/// message is coalesced) and shown after OK. When the last one is dismissed the
/// window is hidden and released, and key status goes back to the app's window,
/// so nothing is left over the app swallowing touches.
@MainActor
final class ActionErrorWindow {
    static let shared = ActionErrorWindow()

    private var window: UIWindow?
    private weak var previousKeyWindow: UIWindow?
    private var showing: String?
    private var queue: [String] = []

    /// Whether the overlay window exists right now (DEBUG proof hooks read it).
    var isPresenting: Bool { window != nil }

    func show(_ text: String) {
        if showing != nil {
            if text != showing, !queue.contains(text) { queue.append(text) }
            return
        }
        present(text)
    }

    private func present(_ text: String) {
        guard let scene = Self.activeScene() else { return }
        let window = self.window ?? makeWindow(in: scene)
        guard let root = window.rootViewController else { return }
        showing = text
        let alert = UIAlertController(title: "Something went wrong", message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel) { [weak self] _ in
            MainActor.assumeIsolated { self?.didDismiss() }
        })
        root.present(alert, animated: true)
    }

    private func makeWindow(in scene: UIWindowScene) -> UIWindow {
        previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        window.backgroundColor = .clear
        window.rootViewController = OverlayRootViewController()
        window.makeKeyAndVisible()
        self.window = window
        return window
    }

    private func didDismiss() {
        showing = nil
        ActionErrors.shared.clear()
        // The handler runs as the alert goes away; wait for the root to have
        // nothing presented before showing the next one or tearing down.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.next() } }
    }

    private func next() {
        guard showing == nil else { return }
        if let root = window?.rootViewController, root.presentedViewController != nil {
            if let coordinator = root.presentedViewController?.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.next() } }
                }
                return
            }
        }
        if !queue.isEmpty {
            present(queue.removeFirst())
            return
        }
        tearDown()
    }

    private func tearDown() {
        guard let window else { return }
        window.isHidden = true
        window.rootViewController = nil
        self.window = nil
        if let previous = previousKeyWindow, previous.windowScene != nil, !previous.isHidden {
            previous.makeKey()
        }
        previousKeyWindow = nil
    }

    private static func activeScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive && $0.windows.contains(where: \.isKeyWindow) }
            ?? scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first
    }
}

/// A transparent root that only hosts the alert. It defers rotation and the
/// status bar to the app so the overlay window changes neither.
private final class OverlayRootViewController: UIViewController {
    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
    }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }
    override var shouldAutorotate: Bool { true }
}
