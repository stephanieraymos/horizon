import SwiftUI

/// What a child ticked off themselves, newest first, with an Untick for anything not really packed.
/// Reads the store live, so an unticked row leaves at once.
struct ChildTicksView: View {
    let store: TripDetailStore
    let child: FamilyMember
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    private var firstName: String { PackingModel.firstName(child.name) }
    private var items: [PackingItem] {
        PackingModel.childTicks(items: store.packing, members: [child]).first?.items ?? []
    }

    /// "Today at 4:12 PM".
    private static let when: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    var body: some View {
        NavigationStack {
            List {
                if items.isEmpty {
                    ContentUnavailableView("Nothing ticked by \(firstName)", systemImage: "checkmark.circle")
                } else {
                    Section {
                        ForEach(items) { row($0) }
                    } footer: {
                        Text("Untick puts an item back on \(firstName)'s list.")
                    }
                }
            }
            .navigationTitle("\(firstName) ticked \(items.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel()
                }
            }
            .task { await store.load(joining: false) }
            .refreshable { await store.load(joining: false) }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await store.load(joining: false) } }
            }
        }
    }

    private func row(_ item: PackingItem) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.s))
            : AnyLayout(HStackLayout(spacing: Theme.Spacing.m))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                PackingName(name: item.item, quantity: item.quantity)
                if let at = item.checkedAt {
                    Text(Self.when.string(from: at)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button("Untick") { Task { await store.togglePacking(item) } }
                .buttonStyle(.bordered).tint(DataKind.packing.color)
                .frame(minHeight: 44)
                .accessibilityLabel("Untick \(item.item)")
        }
    }
}
