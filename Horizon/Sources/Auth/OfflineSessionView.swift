import SwiftUI

/// Signed in, but the expired token can't be refreshed yet (horizon#16). Retries while on
/// screen and on return to the foreground; success swaps in the app.
struct OfflineSessionView: View {
    @Environment(StoredSessionWatch.self) private var storedSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var retrying = false

    var body: some View {
        ContentUnavailableView {
            Label("You're Offline", systemImage: "wifi.slash")
        } description: {
            Text("You're still signed in. Horizon opens as soon as it can connect.")
        } actions: {
            Button("Try Again") { Task { await retry() } }
                .buttonStyle(.borderedProminent)
                .tint(Theme.Colors.brand)
                .disabled(retrying)
            // The way out if the session never comes back.
            Button("Sign Out") { Task { await storedSession.signOut() } }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                await retry()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await retry() } }
        }
    }

    private func retry() async {
        guard !retrying else { return }
        retrying = true
        await storedSession.retry()
        retrying = false
    }
}
