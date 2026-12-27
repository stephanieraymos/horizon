import SwiftUI

/// The Overview tab's cards (redesign T4): Next up, key facts, who's going. One card surface
/// (`horizonCard`), kind colours for meaning, and every state spelled out in text.

// MARK: - Next up

struct OverviewNextUpCard: View {
    let items: [OverviewNextUpItem]
    let progress: OverviewProgress
    /// A booking row opens its detail sheet.
    let openBooking: (Reservation) -> Void
    /// A to-do row switches to the Packing and to-dos tab.
    let openTodos: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(kind: .itinerary, title: "Next up")
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider() }
                row(item, isFirst: index == 0)
            }
            if !progress.isEmpty {
                if !items.isEmpty { Divider() }
                FlowLayout(spacing: Theme.Spacing.s) {
                    if let text = progress.packingText { KindChip(.packing, text, symbol: "bag") }
                    if let text = progress.todoText { KindChip(.todo, text, symbol: "checkmark.circle") }
                }
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func row(_ item: OverviewNextUpItem, isFirst: Bool) -> some View {
        switch item {
        case .todo(let todo):
            let overdue = OverviewModel.isOverdue(todo, today: Date())
            Button(action: openTodos) {
                rowLabel(kind: .todo, symbol: overdue ? "exclamationmark.circle" : nil,
                         title: todo.title.nilIfBlank ?? "To-do",
                         subtitle: todoSubtitle(todo, overdue: overdue), isFirst: isFirst)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Packing and to-dos")
        case .booking(let res):
            Button { openBooking(res) } label: {
                rowLabel(kind: .booking, symbol: res.type.systemImage,
                         title: res.title.nilIfBlank ?? res.type.label,
                         subtitle: bookingSubtitle(res), isFirst: isFirst)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the booking")
        }
    }

    private func rowLabel(kind: DataKind, symbol: String?, title: String, subtitle: String?,
                          isFirst: Bool) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            KindIconTile(kind, symbol: symbol, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                if let subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: Theme.Spacing.s)
            if isFirst { KindChip(kind, "Next") }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func todoSubtitle(_ todo: TripTodo, overdue: Bool) -> String {
        guard let due = todo.dueDate else { return "To-do, no date" }
        let day = due.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return overdue ? "Overdue, was due \(day)" : "To-do, due \(day)"
    }

    private func bookingSubtitle(_ res: Reservation) -> String {
        guard let start = res.startAt else { return res.type.label }
        let when = start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
        return "\(res.type.label), \(when)"
    }
}

// MARK: - Key facts

struct OverviewFact: Identifiable, Equatable {
    let title: String
    let value: String
    let symbol: String
    let kind: DataKind
    var id: String { title }
}

struct OverviewKeyFactsCard: View {
    let facts: [OverviewFact]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(facts.enumerated()), id: \.element.id) { index, fact in
                if index > 0 { Divider() }
                factRow(fact)
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }

    private func factRow(_ fact: OverviewFact) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Theme.Spacing.s))
        return layout {
            Label {
                Text(fact.title).foregroundStyle(.secondary)
            } icon: {
                Image(systemName: fact.symbol).foregroundStyle(fact.kind.color)
            }
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: Theme.Spacing.s) }
            Text(fact.value).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Who's going

struct PassportNotice: Identifiable, Equatable {
    let name: String
    let expired: Bool
    var id: String { name }
}

/// "Passport check": an icon, a title and a sentence per traveller, so the warning never relies
/// on colour. Has no card of its own; the caller puts it in one.
struct PassportCheckRow: View {
    let notices: [PassportNotice]
    /// Opens Travelers and Documents, where the passport dates live.
    var open: (() -> Void)?

    var body: some View {
        if let open {
            Button(action: open) { content }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Travelers and Documents")
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Passport check", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.bold())
                .foregroundStyle(DataKind.todo.color)
            ForEach(notices) { n in
                Text(n.expired
                     ? "\(n.name)'s passport is expired."
                     : "\(n.name)'s passport expires within 6 months of departure — some countries require 6 months' validity.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
            }
            if open != nil {
                Label("Travelers and Documents", systemImage: "person.text.rectangle")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DataKind.todo.color)
                    .frame(minHeight: 32, alignment: .leading)
            }
        }
        .padding(Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DataKind.todo.tint, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// The travellers of a trip (names only, read-only) with the passport check on top. Parties and
/// gatherings use `AttendeesSection` instead.
struct OverviewTravellersCard: View {
    let names: [String]
    let notices: [PassportNotice]
    var openDocuments: (() -> Void)?
    @Environment(FamilyStore.self) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(kind: .people, title: "Who's going",
                          meta: names.isEmpty ? nil : "\(names.count) \(names.count == 1 ? "traveller" : "travellers")")
            if !notices.isEmpty { PassportCheckRow(notices: notices, open: openDocuments) }
            if !names.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(names, id: \.self) { name in
                            VStack(spacing: 4) {
                                PersonAvatar(name: name, avatarURL: family.members.first { $0.name == name }?.avatarURL, size: 44)
                                Text(name.split(separator: " ").first.map(String.init) ?? name)
                                    .font(.caption).lineLimit(1)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }
}
