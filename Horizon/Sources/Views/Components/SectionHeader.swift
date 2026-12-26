import SwiftUI

/// One section title style everywhere: kind tile, title3 title, optional meta, optional add.
struct SectionHeader: View {
    let kind: DataKind
    let title: String
    var meta: String?
    var add: (() -> Void)?

    init(kind: DataKind, title: String, meta: String? = nil, add: (() -> Void)? = nil) {
        self.kind = kind
        self.title = title
        self.meta = meta
        self.add = add
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            KindIconTile(kind, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let meta { Text(meta).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: Theme.Spacing.s)
            if let add {
                Button(action: add) { Label("Add", systemImage: "plus").labelStyle(.iconOnly) }
                    .buttonStyle(.borderless)
                    .tint(kind.color)
                    .accessibilityLabel("Add to \(title)")
            }
        }
    }
}
