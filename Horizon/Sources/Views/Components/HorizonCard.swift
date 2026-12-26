import SwiftUI

/// The ONE card surface: `Theme.Colors.card` on a continuous `Theme.Radius.card` shape.
/// Nothing else in the redesigned screens defines a card fill.
struct HorizonCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Theme.Colors.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }
}

extension View {
    func horizonCard() -> some View { modifier(HorizonCardModifier()) }
}
