import SwiftUI
import AppShellKit

/// A name with its quantity. 1 means "no number" and is not shown.
struct PackingName: View {
    let name: String
    let quantity: Int
    var done = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(name)
                .strikethrough(done)
                .foregroundStyle(done ? .secondary : FamilyPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if quantity > 1 {
                Text("×\(quantity)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityLabel("quantity \(quantity)")
            }
        }
    }
}

/// "A child ticked this themselves": their avatar with a small check.
struct ChildTickMark: View {
    let child: FamilyMember

    var body: some View {
        PersonAvatar(name: child.name, avatarURL: child.avatarURL, size: 20)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .bold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(DataKind.packing.glyph, DataKind.packing.color)
                    .offset(x: 4, y: 3)
            }
            .padding(.trailing, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("ticked by \(PackingModel.firstName(child.name))")
    }
}

/// An Each person line shown once: how many copies are packed, and a tick chip for each person.
/// `tapsViaCaller` as in `PackingRow`.
struct PackLineRow: View {
    let line: PackLine
    var subtitle: String?
    var tapsViaCaller = false
    let members: [FamilyMember]
    let onToggle: (PackingItem) -> Void
    let onTap: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var copies: [(item: PackingItem, name: String)] {
        line.items.map { item in
            (item, members.first { $0.id == item.memberID }.map { PackingModel.firstName($0.name) } ?? "Someone")
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.xs) {
            // At accessibility sizes the count is written out instead, so the name gets the width.
            if !typeSize.isAccessibilitySize { ring }
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                if tapsViaCaller { label } else { Button(action: onTap) { label }.buttonStyle(.plain) }
                FlowLayout(spacing: Theme.Spacing.s) {
                    ForEach(copies, id: \.item.id) { copy in
                        PackPersonChip(item: line.name, person: copy.name, isOn: copy.item.checked,
                                       tickedBy: PackingModel.tickedByChild(copy.item, members: members)) {
                            onToggle(copy.item)
                        }
                    }
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
    }

    private var ring: some View {
        ProgressRing(kind: .packing, fraction: line.counts.fraction, lineWidth: 4)
            .overlay {
                Text("\(line.counts.packed)/\(line.counts.total)")
                    .font(.caption2.weight(.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .padding(6)
            }
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityHidden(true)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 1) {
            PackingName(name: line.name, quantity: line.quantity, done: line.counts.isComplete)
            if let subtitle = subtitle?.nilIfBlank {
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            if typeSize.isAccessibilitySize {
                Text("\(line.counts.packed) of \(line.counts.total) packed").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(line.counts.packed) of \(line.counts.total) packed")
        .accessibilityAddTraits(tapsViaCaller ? .isButton : [])
    }
}

/// One person's tick on an Each person line.
private struct PackPersonChip: View {
    let item: String
    let person: String
    let isOn: Bool
    let tickedBy: FamilyMember?
    let action: () -> Void

    private var value: String {
        guard isOn else { return "Not packed" }
        return tickedBy.map { "Packed, ticked by \(PackingModel.firstName($0.name))" } ?? "Packed"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let tickedBy {
                    ChildTickMark(child: tickedBy)
                } else {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isOn ? DataKind.packing.color : .secondary)
                }
                Text(person).foregroundStyle(isOn ? DataKind.packing.color : FamilyPalette.ink)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(isOn ? DataKind.packing.tint : FamilyPalette.groundGrouped, in: Capsule())
            .overlay(Capsule().stroke(isOn ? Color.clear : Theme.Colors.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item), \(person)")
        .accessibilityValue(value)
        .accessibilityAddTraits(.isButton)
    }
}

/// "Add a quantity" until there is one, then a 1 to 99 stepper.
struct PackQuantityField: View {
    @Binding var quantity: Int
    @State private var expanded = false

    var body: some View {
        if quantity > 1 || expanded {
            Stepper(value: $quantity, in: 1...99) {
                HStack {
                    Text("Quantity")
                    Spacer(minLength: Theme.Spacing.s)
                    Text("×\(quantity)").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .accessibilityValue("\(quantity)")
        } else {
            Button("Add a quantity", systemImage: "plus") {
                expanded = true
                quantity = 2
            }
        }
    }
}

/// What a delete is about: one person's copy, a whole line, or a single item.
struct PackingDeleteTarget {
    let line: PackLine
    /// Set where one person's list is shown, so that copy can be removed alone.
    let copy: PackingItem?

    init?(_ item: PackingItem, in items: [PackingItem], onOneList: Bool) {
        guard let line = PackingModel.lines(items).first(where: { $0.items.contains { $0.id == item.id } }) else { return nil }
        self.line = line
        copy = onOneList && line.kind == .each ? item : nil
    }
}

extension View {
    /// Asks before a packing delete. A copy of an Each person line offers its own list or every list.
    func confirmPackingDelete(_ target: Binding<PackingDeleteTarget?>, store: TripDetailStore,
                              members: [FamilyMember]) -> some View {
        confirmationDialog(target.wrappedValue.map { "Delete \($0.line.name)?" } ?? "", isPresented: Binding(
            get: { target.wrappedValue != nil }, set: { if !$0 { target.wrappedValue = nil } }),
            titleVisibility: .visible, presenting: target.wrappedValue) { t in
            let ids = t.line.items.map(\.id)
            if t.line.kind == .each, ids.count > 1 {
                if let copy = t.copy {
                    let who = members.first { $0.id == copy.memberID }.map { PackingModel.firstName($0.name) }
                    Button(who.map { "Remove from \($0)'s list" } ?? "Remove from this list", role: .destructive) {
                        Task { await store.deletePackingLine(ids: [copy.id]) }
                    }
                }
                Button("Delete from all \(ids.count) lists", role: .destructive) {
                    Task { await store.deletePackingLine(ids: ids) }
                }
            } else {
                Button("Delete", role: .destructive) {
                    Task {
                        if t.line.kind == .each { await store.deletePackingLine(ids: ids) }
                        else { await store.deletePacking(t.line.items[0]) }
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
