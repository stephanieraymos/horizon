import SwiftUI

/// Solid kind-coloured square with a light glyph. Size scales with Dynamic Type; the
/// glyph is an `.overlay`, so a scaled symbol never widens its container.
struct KindIconTile: View {
    let kind: DataKind
    /// Optional override, for a row whose icon is chosen by its type (a hotel is a bed).
    var symbol: String?
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 36

    init(_ kind: DataKind, symbol: String? = nil, size: CGFloat = 36) {
        self.kind = kind
        self.symbol = symbol
        _side = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
            .fill(kind.color)
            .frame(width: side, height: side)
            .overlay {
                Image(systemName: symbol ?? kind.symbol)
                    .font(.system(size: side * 0.5, weight: .semibold))
                    .foregroundStyle(kind.glyph)
            }
            .accessibilityHidden(true)
    }
}
