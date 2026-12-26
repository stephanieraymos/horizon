import SwiftUI

extension View {
    /// "Every delete asks first". Uses `confirmationDialog(_:item:)`, so the button reads the
    /// closure's item and never a `@State` the dismissal has already cleared.
    func confirmDelete<Item>(item: Binding<Item?>, title: @escaping (Item) -> String,
                             message: @escaping (Item) -> String? = { _ in nil },
                             confirmLabel: String = "Delete",
                             action: @escaping (Item) -> Void) -> some View {
        confirmationDialog(item.wrappedValue.map(title) ?? "", isPresented: Binding(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }),
            titleVisibility: .visible, presenting: item.wrappedValue) { value in
            Button(confirmLabel, role: .destructive) { action(value) }
            Button("Cancel", role: .cancel) {}
        } message: { value in
            if let text = message(value) { Text(text) }
        }
    }
}
