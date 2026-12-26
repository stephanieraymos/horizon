import SwiftUI
import AppShellKit

/// A date's read view (redesign H2), opened from Home: photo, title, when, stops, who's going and
/// notes. Edit hands the date back to the host (which closes this sheet and opens `DateNightEditView`
/// from its `onDismiss`); Delete confirms here. The Dates tab is unchanged and still opens the editor.
struct DateDetailView: View {
    let date: DateNight
    var onEdit: () -> Void
    /// Called after a successful delete, so the host can refresh what it shows.
    var onDeleted: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(DateNightsStore.self) private var dates
    @Environment(FamilyStore.self) private var family
    @State private var deleting: DateNight?

    /// People the row says are going, in the stored order; an id with no roster match is left out.
    private var going: [FamilyMember] {
        date.withPersonIDs.compactMap { id in family.members.first { $0.id == id } }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    photo
                    header
                    if !going.isEmpty { goingCard }
                    if let stops = date.destinations, !stops.isEmpty { stopsCard(stops) }
                    if let notes = date.notes?.nilIfBlank { textCard("Notes", notes) }
                    if date.isPast, let review = date.reviewNotes?.nilIfBlank { textCard("How it went", review) }
                    actionsCard
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.Colors.background)
            .navigationTitle("Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel()
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Edit", systemImage: "pencil") { edit() }.horizonToolbarLabel()
                }
            }
        }
        .confirmDelete(item: $deleting,
                       title: { "Delete \"\($0.title)\"?" },
                       message: { _ in "This date is removed for everyone in the family." },
                       action: { d in
                           Task {
                               // A failed delete is reported by the store; the sheet stays so she can retry.
                               if await dates.delete(d) { onDeleted(); dismiss() }
                               else { ActionErrors.shared.report(dates.error ?? "Couldn't delete the date.") }
                           }
                       })
    }

    // MARK: Pieces

    @ViewBuilder private var photo: some View {
        if let path = date.photoURL?.nilIfBlank {
            Color.clear
                .aspectRatio(2.0, contentMode: .fit)
                .overlay {
                    CachedStorageImage(path: path) { BrandArcs(symbol: "heart") }
                        .scaledToFill()
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.Spacing.s) {
                KindChip(.date, date.category ?? "Date", symbol: "heart")
                if date.ideaOnly { KindChip(.date, "Idea") }
            }
            Text(date.title).font(.title2.weight(.bold))
            if let at = date.scheduledAt {
                Text(at.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute()))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if date.isPast, let rating = date.rating {
                HStack(spacing: 1) {
                    ForEach(1..<6) { i in Image(systemName: i <= rating ? "star.fill" : "star").font(.caption) }
                }
                .foregroundStyle(DataKind.date.color)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Rated \(rating) of 5")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var goingCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Who's going").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(going) { person in
                HStack(spacing: Theme.Spacing.s + 4) {
                    PersonAvatar(name: person.name, avatarURL: person.avatarURL, size: 32)
                    Text(person.name).font(.body)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }

    private func stopsCard(_ stops: [DateNightDestination]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(stops.count > 1 ? "Stops" : "Place")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.bottom, Theme.Spacing.s)
            ForEach(stops) { stop in
                Button { if let url = mapsURL(stop) { openURL(url) } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s + 4) {
                        Image(systemName: "mappin.and.ellipse").foregroundStyle(DataKind.date.color)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stop.name).font(.body).foregroundStyle(FamilyPalette.ink)
                                .multilineTextAlignment(.leading)
                            if let address = stop.address?.nilIfBlank {
                                Text(address).font(.subheadline).foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 6)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(mapsURL(stop) == nil)
                .accessibilityHint("Opens in Maps")
                if stop.id != stops.last?.id { Divider() }
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }

    private func mapsURL(_ stop: DateNightDestination) -> URL? {
        if let s = stop.mapsURL?.nilIfBlank, let url = URL(string: s) { return url }
        guard let q = (stop.address?.nilIfBlank ?? stop.name.nilIfBlank)?
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        return URL(string: "https://maps.apple.com/?q=\(q)")
    }

    private func textCard(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.body).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }

    private var actionsCard: some View {
        VStack(spacing: 0) {
            actionRow("Edit date", systemImage: "pencil") { edit() }
            Divider().padding(.leading, Theme.Spacing.m)
            actionRow("Delete date", systemImage: "trash", role: .destructive) { deleting = date }
        }
        .horizonCard()
    }

    private func actionRow(_ title: String, systemImage: String, role: ButtonRole? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.Spacing.m)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Hands the date to the host, then closes; the host opens the editor from its `onDismiss`.
    private func edit() {
        onEdit()
        dismiss()
    }
}
