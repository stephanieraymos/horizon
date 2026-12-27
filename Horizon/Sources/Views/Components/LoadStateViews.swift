import SwiftUI

/// Unknown is not empty: loading, failed and empty are three different screens.
enum LoadState: Equatable {
    case loading
    case failed(String)
    case empty
    case loaded
}

/// Wraps content. `.loaded` shows it; `.loading` keeps whatever content exists under a skeleton
/// wash (or a placeholder when there is none); `.failed` and `.empty` replace it.
struct LoadStateView<Content: View, Empty: View>: View {
    let state: LoadState
    var retry: () -> Void
    @ViewBuilder var empty: () -> Empty
    @ViewBuilder var content: () -> Content

    var body: some View {
        switch state {
        case .loaded:
            content()
        case .loading:
            content()
                .redacted(reason: .placeholder)
                .allowsHitTesting(false)
                .accessibilityLabel("Loading")
        case .failed(let message):
            VStack(spacing: Theme.Spacing.s) {
                Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(message).font(.subheadline).multilineTextAlignment(.center)
                Button("Try again", action: retry).buttonStyle(HorizonPrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity)
            .padding(Theme.Spacing.m)
            .horizonCard()
        case .empty:
            empty()
        }
    }
}

/// Empty state: a message and its actions.
struct EmptyStateCard<Actions: View>: View {
    let kind: DataKind
    let title: String
    var message: String?
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            KindIconTile(kind, size: 44)
            Text(title).font(.headline)
            if let message { Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            actions()
        }
        .frame(maxWidth: .infinity)
        .padding(Theme.Spacing.m)
        .horizonCard()
    }
}

/// Grey placeholder cards for a screen that has nothing to show yet; `LoadStateView(.loading)`
/// washes them with `.redacted`.
struct SkeletonCards: View {
    var count = 3
    var height: CGFloat = 120
    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    Text("Placeholder title").font(.headline)
                    Text("Placeholder detail text").font(.subheadline)
                }
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                .padding(Theme.Spacing.m)
                .horizonCard()
            }
        }
        .padding(.horizontal)
    }
}
