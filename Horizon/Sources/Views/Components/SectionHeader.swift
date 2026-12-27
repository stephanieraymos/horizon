import SwiftUI

/// One section title style everywhere: kind tile, title3 title, optional meta, optional add.
/// `count` is a short figure that stays on the title's row (Do next's open count). At
/// accessibility sizes the tile and add button take their own row so the title gets the full
/// width and never breaks mid-word.
struct SectionHeader: View {
    let kind: DataKind
    let title: String
    var meta: String?
    var count: String?
    var add: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    init(kind: DataKind, title: String, meta: String? = nil, count: String? = nil, add: (() -> Void)? = nil) {
        self.kind = kind
        self.title = title
        self.meta = meta
        self.count = count
        self.add = add
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack(spacing: Theme.Spacing.s) {
                    KindIconTile(kind, size: 20)
                    Spacer(minLength: Theme.Spacing.s)
                    addButton
                }
                titleBlock
            }
        } else {
            HStack(spacing: Theme.Spacing.s) {
                KindIconTile(kind, size: 28)
                titleBlock
                Spacer(minLength: Theme.Spacing.s)
                addButton
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                if let count {
                    Text(count).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            if let meta {
                Text(meta).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var addButton: some View {
        if let add {
            Button(action: add) { Label("Add", systemImage: "plus").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44) }
                .buttonStyle(.borderless)
                .tint(kind.color)
                .accessibilityLabel("Add to \(title)")
        }
    }
}
