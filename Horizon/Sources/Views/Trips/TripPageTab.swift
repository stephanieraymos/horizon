import SwiftUI
import AppShellKit

/// The five tabs of the trip page (redesign T1). Raw values are the names a
/// `-HorizonDemoRoute trip:<name>:<tab>` launch argument uses (`DemoMode.TripTab`).
enum TripPageTab: String, CaseIterable, Identifiable, Hashable {
    case overview, itinerary, pack, money, files

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview:  "Overview"
        case .itinerary: "Itinerary"
        case .pack:      "Packing and to-dos"
        case .money:     "Money"
        case .files:     "Notes and files"
        }
    }

    /// The kind whose colour and icon the tab wears.
    var kind: DataKind {
        switch self {
        case .overview:  .place
        case .itinerary: .itinerary
        case .pack:      .packing
        case .money:     .money
        case .files:     .note
        }
    }

    /// Tabs that read the per-trip `TripDetailStore` fetch, so they show a skeleton / failed card
    /// until it has loaded. Overview reads only the trip itself.
    var needsDetail: Bool { self != .overview }

    /// Every plan kind gets all five tabs: a party still has bookings, a schedule, a checklist,
    /// money, notes and links (only packing and documents inside them are travel-only).
    static func tabs(for kind: PlanKind) -> [TripPageTab] { allCases }

    /// The tab to show, from what was remembered. Always Overview when nothing was, including
    /// for a finished trip.
    static func initial(remembered: TripPageTab?) -> TripPageTab { remembered ?? .overview }
}

/// Pure header rules.
enum TripHeaderRules {
    /// A dated plan that starts and ends on the same civil day (no return date counts too).
    static func isOneDay(depart: Date?, return ret: Date?, calendar: Calendar = .current) -> Bool {
        guard let depart else { return false }
        guard let ret else { return true }
        return calendar.isDate(depart, inSameDayAs: ret)
    }
}

/// The rail of tab chips under the header. `TopPinnedHorizontalScrollView` because it can
/// sit at the top of a page (iOS 27 inset trap).
struct TripTabRail: View {
    let tabs: [TripPageTab]
    let selected: TripPageTab
    let select: (TripPageTab) -> Void

    var body: some View {
        // The proxy reaches the kit's inner ScrollView, so the selected chip can be brought into view.
        ScrollViewReader { proxy in
            rail
                .clippedBesideVerticalBar()
                .onAppear {
                    // Next turn: the chips aren't laid out yet at appear.
                    Task { @MainActor in proxy.scrollTo(selected.id, anchor: .center) }
                }
                .onChange(of: selected) { _, tab in
                    withAnimation { proxy.scrollTo(tab.id, anchor: .center) }
                }
        }
    }

    private var rail: some View {
        TopPinnedHorizontalScrollView {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(tabs) { tab in
                    let on = tab == selected
                    Button { select(tab) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.kind.symbol).accessibilityHidden(true)
                            Text(tab.title).lineLimit(1)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(on ? tab.kind.glyph : tab.kind.color)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .background(on ? tab.kind.color : Theme.Colors.card, in: Capsule())
                        .overlay(Capsule().stroke(Theme.Colors.hairline))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal)
        }
    }
}

extension View {
    /// Keeps a horizontal scroller out from under the unfolded Duo's trailing strip, where the tab
    /// icons float: a scroll view draws past its frame into the safe area. No change anywhere else.
    @ViewBuilder func clippedBesideVerticalBar() -> some View {
        if #available(iOS 27.1, *) { modifier(ClipBesideVerticalBar()) } else { self }
    }
}

@available(iOS 27.1, *)
private struct ClipBesideVerticalBar: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var verticalEdge
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        // The shape changes, not the view tree, so a fold keeps the scroller and its position.
        content.clipShape(Rectangle().inset(by: verticalEdge != nil && horizontalSizeClass == .regular ? 0 : -1000))
    }
}
