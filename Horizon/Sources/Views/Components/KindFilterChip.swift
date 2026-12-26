import SwiftUI
import AppShellKit

/// The ONE filter-chip design: a capsule that fills with its kind colour when selected, a quiet
/// outline when not. (`KindChip` is the static label; this one is a button.)
struct KindFilterChip: View {
    let kind: DataKind
    let label: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(active ? kind.glyph : FamilyPalette.ink)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(minHeight: 44)
                .background(active ? kind.color : FamilyPalette.groundGrouped, in: Capsule())
                .overlay(Capsule().stroke(active ? Color.clear : Theme.Colors.hairline))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
