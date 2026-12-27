import SwiftUI

/// Neutral primary button: label on a neutral fill. Colour means data, not buttons.
/// Light #1C1C1E with white, dark #F2F2F7 with black.
struct HorizonPrimaryButtonStyle: ButtonStyle {
    static let fill = Color(light: 0x1C1C1E, dark: 0xF2F2F7)
    static let label = Color(light: 0xFFFFFF, dark: 0x000000)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Self.label)
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(Self.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
