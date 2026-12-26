import SwiftUI

/// The ONE checkbox: a circle that fills with its kind colour when on. A real `Button` with a
/// name and a state for VoiceOver, and a 44 pt hit target whatever the row's text size.
struct KindCheckbox: View {
    let kind: DataKind
    let isOn: Bool
    /// What the box is for ("Sunscreen"), spoken as the label.
    let label: String
    var onValue: String = "Done"
    var offValue: String = "Not done"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isOn ? kind.color : Color.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? onValue : offValue)
    }
}
