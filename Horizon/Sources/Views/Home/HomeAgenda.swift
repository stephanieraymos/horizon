import SwiftUI
import AppShellKit

/// One agenda row: a kind tile, the title, when and where, and the countdown wording. The
/// whole row is ONE plain Button; its context menu offers the same open (one gesture per row).
struct HomeAgendaRow: View {
    let item: HomeAgendaItem
    let open: (HomeAgendaItem) -> Void
    /// A booking row's second destination (its plan), offered in the context menu only.
    var openPlan: ((HomeAgendaItem) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At accessibility sizes the tile stacks above the text, so the text gets the full width.
        let rowLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.s))
            : AnyLayout(HStackLayout(spacing: Theme.Spacing.s + 4))
        Button { open(item) } label: {
            HStack(spacing: Theme.Spacing.s + 4) {
                rowLayout {
                    KindIconTile(item.dataKind, symbol: item.symbol)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.body.weight(.semibold)).foregroundStyle(FamilyPalette.ink)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2).multilineTextAlignment(.leading)
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2).multilineTextAlignment(.leading)
                        // At accessibility sizes the chip stacks under the title instead of squeezing it.
                        if typeSize.isAccessibilitySize { chip.padding(.top, 2) }
                    }
                }
                Spacer(minLength: Theme.Spacing.s)
                if !typeSize.isAccessibilitySize { chip }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { open(item) } label: { Label(openLabel, systemImage: "arrow.up.right") }
            if item.kind == .reservation, let openPlan {
                Button { openPlan(item) } label: { Label("Open plan", systemImage: "airplane") }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(openLabel)
    }

    private var chip: some View {
        KindChip(item.dataKind, item.wording.text)
            // Rigid width only while it fits beside the title; at accessibility sizes it may wrap, or a
            // wide chip made the whole page wider than the screen (redesign D1).
            .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
    }

    private var subtitle: String {
        [item.whenText, item.detail].compactMap { $0 }.joined(separator: " · ")
    }

    private var openLabel: String {
        switch item.kind {
        case .plan:               "Open plan"
        case .reservation:        "Open booking"
        case .date:               "Open date"
        case .countdown:          "Open countdown"
        }
    }
}

/// Rows in one card with dividers between them.
struct HomeAgendaCard: View {
    let items: [HomeAgendaItem]
    let open: (HomeAgendaItem) -> Void
    var openPlan: ((HomeAgendaItem) -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                HomeAgendaRow(item: item, open: open, openPlan: openPlan)
                if item.id != items.last?.id { Divider() }
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }
}

/// "Before that": what happens before the hero, drawn only when something does.
struct HomeBeforeThat: View {
    let item: HomeAgendaItem
    let open: (HomeAgendaItem) -> Void
    var openPlan: ((HomeAgendaItem) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Before that").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .textCase(.uppercase).accessibilityAddTraits(.isHeader)
            HomeAgendaCard(items: [item], open: open, openPlan: openPlan)
        }
    }
}

/// The agenda: filter chips, then Today / Next 7 days / months, every row opening something.
struct HomeAgenda: View {
    let model: HomeAgendaModel
    @Binding var filter: HomeAgendaFilter
    let open: (HomeAgendaItem) -> Void
    var openPlan: ((HomeAgendaItem) -> Void)? = nil
    let showAllCountdowns: () -> Void

    @AppStorage("events.showBirthdays") private var showBirthdays = true
    @AppStorage("events.showHolidays") private var showHolidays = true
    @AppStorage("countdowns.showPeriods") private var showPeriods = true

    var body: some View {
        let sections = model.sections(for: filter)
        VStack(alignment: .leading, spacing: Theme.Spacing.s + 4) {
            SectionHeader(kind: .itinerary, title: "Agenda",
                          meta: "\(model.items.filter { $0.matches(filter) }.count)")
            chips
            if sections.isEmpty {
                Text("Nothing of this kind is coming up.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Spacing.m)
                    .horizonCard()
            }
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 6) {
                    Text(section.title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .textCase(.uppercase).accessibilityAddTraits(.isHeader)
                    HomeAgendaCard(items: section.items, open: open, openPlan: openPlan)
                }
            }
            Button(action: showAllCountdowns) {
                Label("All countdowns", systemImage: "hourglass").font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .tint(DataKind.countdown.color)
            .frame(minHeight: 44)
            shownLine
        }
    }

    // MARK: Filter chips

    private var chips: some View {
        TopPinnedHorizontalScrollView {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(HomeAgendaFilter.allCases) { f in
                    Button { filter = f } label: {
                        Text(f.title).font(.subheadline.weight(.semibold))
                            .foregroundStyle(filter == f ? HorizonPrimaryButtonStyle.label : FamilyPalette.ink)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .frame(minHeight: 44)
                            .background(filter == f ? HorizonPrimaryButtonStyle.fill : Theme.Colors.card, in: Capsule())
                            .overlay(Capsule().stroke(Theme.Colors.hairline))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(filter == f ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter the agenda")
    }

    // MARK: Birthdays and holidays line (H-46)

    private var shownLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(shownText).font(.footnote).foregroundStyle(.secondary)
            Menu {
                Toggle(isOn: $showBirthdays) { Label("Birthdays from People", systemImage: "birthday.cake") }
                Toggle(isOn: $showHolidays) { Label("Holidays", systemImage: "star") }
                Toggle(isOn: $showPeriods) { Label("This month & year", systemImage: "chart.bar.fill") }
            } label: {
                Text("Change").font(.footnote.weight(.semibold))
            }
        }
    }

    private var shownText: String {
        switch (showBirthdays, showHolidays) {
        case (true, true):   "Showing birthdays from People and holidays."
        case (true, false):  "Showing birthdays from People. Holidays are hidden."
        case (false, true):  "Showing holidays. Birthdays from People are hidden."
        case (false, false): "Birthdays and holidays are hidden."
        }
    }
}
