import AppShellKit
import SwiftUI

/// The links group inside "Documents and links" (redesign T6): links attached to an event/trip
/// (venue page, registry, menu, tickets…), stored in the shared `tm_links` table with
/// `type = ["event"]`. No card of its own: `TripDocumentsSection` supplies the surface.
struct TripLinksSection: View {
    let store: TripDetailStore
    var kind: PlanKind = .trip

    @Environment(\.openURL) private var openURL
    @State private var showAdd = false
    @State private var deleting: EventLink?
    @AppStorage private var collapsed: Bool

    init(store: TripDetailStore, kind: PlanKind = .trip) {
        self.store = store
        self.kind = kind
        _collapsed = AppStorage(wrappedValue: false, "trip.links.collapsed.\(store.tripID.uuidString)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Button { withAnimation(.snappy) { collapsed.toggle() } } label: {
                    HStack(spacing: 6) {
                        Text("Links").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Links")
                .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
                if !store.links.isEmpty { KindChip(.doc, "\(store.links.count)") }
                Spacer()
                Button { showAdd = true } label: {
                    Label("Add link", systemImage: "plus").labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .tint(DataKind.doc.color)
                .accessibilityLabel("Add link")
            }

            if !collapsed {
                if store.links.isEmpty {
                    Text("Add links — the venue page, registry, menu, tickets, or directions.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(store.links) { link in
                        Button { if let u = link.openURL { openURL(u) } } label: {
                            HStack(spacing: Theme.Spacing.s + 2) {
                                KindIconTile(.doc, symbol: "link", size: 32)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(link.displayTitle).font(.subheadline.weight(.medium))
                                        .foregroundStyle(FamilyPalette.ink).lineLimit(1)
                                    if let host = link.openURL?.host {
                                        Text(host).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = link }
                        }
                    }
                }
            }
        }
        .foldSafeSheet(isPresented: $showAdd) {
            AddLinkView(store: store)
        }
        .confirmDelete(item: $deleting,
                       title: { "Delete \($0.displayTitle)?" },
                       action: { link in Task { await store.deleteLink(link) } })
    }
}

private struct AddLinkView: View {
    let store: TripDetailStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var url = ""
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title (optional)", text: $title)
                TextField("URL", text: $url)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
            }
            .navigationTitle("Add Link")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Add") {
                            isSaving = true
                            Task {
                                // Stay open on failure (reported via ActionErrors).
                                if await store.addLink(title: title, url: url) { dismiss() } else { isSaving = false }
                            }
                        }
                        .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }
}
