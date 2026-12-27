import SwiftUI
import AppShellKit

/// The line under the field after something was added at once: what happened, and Undo while it can.
struct QuickAddNotice: Equatable, Identifiable {
    let id = UUID()
    let message: String
    let canUndo: Bool
}

/// The persistent quick-add bar (redesign Q1). A real control, so the page docks it with
/// `.safeAreaInset(edge: .bottom)`; it stays compact: one row (a "+" menu, the field, Add), plus a
/// one-line hint or notice above it. It owns no sheet: every choice goes back to the page through
/// `submit` / `choose`, and the page opens the existing editor from its one sheet owner.
struct QuickAddBar: View {
    @Binding var text: String
    let tab: TripPageTab
    let isTravel: Bool
    /// Kinds the "+" menu offers (the page drops Packing item for a party).
    let kinds: [QuickAddKind]
    let notice: QuickAddNotice?
    /// Add pressed (or Return) with non-empty text.
    let submit: (QuickAddRoute) -> Void
    /// A kind picked from the "+" menu.
    let choose: (QuickAddKind) -> Void
    let undo: () -> Void
    let dismissNotice: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focused: Bool

    private var route: QuickAddRoute? { QuickAddRouter.route(text, tab: tab, isTravel: isTravel) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let notice {
                HStack(spacing: Theme.Spacing.s) {
                    Text(notice.message).font(.footnote).lineLimit(2)
                    Spacer(minLength: 0)
                    if notice.canUndo {
                        Button("Undo", action: undo)
                            .buttonStyle(.borderless).font(.footnote.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                    Button(action: dismissNotice) { Image(systemName: "xmark").font(.footnote) }
                        .buttonStyle(.borderless)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Dismiss")
                }
                .task(id: notice.id) {
                    try? await Task.sleep(for: .seconds(6))
                    if !Task.isCancelled { dismissNotice() }
                }
            } else if let route, !typeSize.isAccessibilitySize {
                Text(QuickAddRouter.hint(for: route))
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.Spacing.xs)
            }
            // One row at every size (menu, field, Add). At accessibility sizes Add is an icon-only circle
            // and the bar's own text is capped, so it never takes a quarter of the screen (redesign D3).
            HStack(spacing: Theme.Spacing.s) {
                plusMenu
                field
                if typeSize.isAccessibilitySize { addIconButton } else { addButton }
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.xs)
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .background(Theme.Colors.background)
        .overlay(alignment: .top) { Rectangle().fill(Theme.Colors.hairline).frame(height: 1) }
    }

    private var plusMenu: some View {
        Menu {
            ForEach(kinds) { kind in
                Button(kind.label, systemImage: kind.systemImage) { choose(kind) }
            }
        } label: {
            Image(systemName: "plus.circle.fill").font(.title2)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .tint(Theme.Colors.brand)
        .accessibilityLabel("Add something to this plan")
    }

    private var field: some View {
        TextField("Add to this plan", text: $text)
            .focused($focused)
            .lineLimit(1)
            .submitLabel(.done)
            .onSubmit(send)
            .padding(.horizontal, Theme.Spacing.s)
            .frame(minHeight: 44)
            .background(Theme.Colors.card, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).stroke(Theme.Colors.hairline))
    }

    private var addButton: some View {
        Button("Add", action: send)
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(Theme.Colors.brand)
            .frame(minHeight: 44)
            .disabled(route == nil)
    }

    private var addIconButton: some View {
        Button(action: send) {
            Image(systemName: "arrow.up.circle.fill").font(.title2)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(Theme.Colors.brand)
        .disabled(route == nil)
        .accessibilityLabel("Add")
    }

    private func send() {
        guard let route else { return }
        submit(route)
    }
}
