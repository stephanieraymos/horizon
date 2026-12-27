import SwiftUI

/// Kind-coloured text on that kind's tint, capsule.
struct KindChip: View {
    let kind: DataKind
    let text: String
    var symbol: String?

    init(_ kind: DataKind, _ text: String, symbol: String? = nil) {
        self.kind = kind
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(text)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(kind.color)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        // The tint sits IN FRONT of the opaque card capsule (a later `.background` is drawn behind).
        .background(kind.tint, in: Capsule())
        .background(Theme.Colors.card, in: Capsule())
    }
}
