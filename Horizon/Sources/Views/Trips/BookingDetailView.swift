import SwiftUI
import UIKit

/// Everything entered on one booking, one tap from its card. Reusable: it takes the
/// reservation and the trip's name (Home opens it too, H2), plus closures for the actions
/// that need the trip's store. Edit is handed back to the host (which closes this sheet and
/// opens `ReservationEditView` from its `onDismiss`); Delete confirms here, then reports back.
struct BookingDetailView: View {
    let reservation: Reservation
    let tripName: String
    /// Confirmation screenshots attached to this booking (image documents with its id).
    var screenshots: [TripDocument] = []
    var onEdit: () -> Void
    /// True while the host readies the editor (Home loads the plan first): Edit shows a spinner.
    var isPreparingEdit = false
    /// Runs the delete; this sheet closes after it returns.
    var onDelete: () async -> Void
    /// "Open trip", only where the sheet is shown outside the trip (Home).
    var onOpenTrip: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var copiedLabel: String?
    @State private var deleting: Reservation?
    @State private var calendarMessage: String?
    @State private var calendarIsError = false

    private var facts: BookingFacts { BookingFacts.make(reservation, screenshotCount: screenshots.count) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    header
                    fieldsCard
                    if let notes = reservation.notes?.nilIfBlank { notesCard(notes) }
                    if !screenshots.isEmpty { screenshotsCard }
                    actionsCard
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.Colors.background)
            .navigationTitle("Booking")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel()
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isPreparingEdit {
                        ProgressView()
                    } else {
                        Button("Edit", systemImage: "pencil") { edit() }.horizonToolbarLabel()
                    }
                }
            }
        }
        .confirmDelete(item: $deleting,
                       title: { "Delete \($0.title.nilIfBlank ?? $0.type.label)?" },
                       message: { _ in "It is removed from this plan, along with its check-in and check-out on the itinerary. This can't be undone." }) { _ in
            Task {
                await onDelete()
                dismiss()
            }
        }
        .alert(calendarIsError ? "Couldn't add to Calendar" : "Added to Calendar",
               item: $calendarMessage) { _ in
            Button("OK", role: .cancel) { calendarMessage = nil }
        } message: { message in Text(message) }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            KindIconTile(.booking, symbol: reservation.type.systemImage, size: 48)
            VStack(alignment: .leading, spacing: 4) {
                KindChip(.booking, reservation.type.label)
                Text(facts.title).font(.title2.weight(.bold))
                if let when = facts.when { Text(when).font(.subheadline).foregroundStyle(.secondary) }
                if let rel = BookingFacts.relativeText(start: reservation.startAt, end: reservation.endAt) {
                    Text(rel).font(.footnote).foregroundStyle(.secondary)
                }
                Text(tripName).font(.footnote).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
    }

    private struct Field: Identifiable {
        let label: String
        let value: String
        var copyable = false
        var id: String { label }
    }

    private var fields: [Field] {
        var out: [Field] = []
        if let c = facts.confirmation { out.append(Field(label: "Confirmation", value: c, copyable: true)) }
        if let s = reservation.startAt {
            out.append(Field(label: reservation.type.startLabel,
                             value: s.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())))
        }
        if let e = reservation.endAt {
            out.append(Field(label: reservation.type.endLabel,
                             value: e.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())))
        }
        if let a = facts.address { out.append(Field(label: "Address", value: a, copyable: true)) }
        if let c = facts.cost { out.append(Field(label: "Cost", value: c)) }
        // Type-specific details first in their declared order, then any other keys A to Z.
        let known = reservation.type.detailFields
        for (key, label) in known {
            if let v = reservation.details[key]?.nilIfBlank { out.append(Field(label: label, value: v)) }
        }
        let knownKeys = Set(known.map(\.key))
        for key in reservation.details.keys.sorted() where !knownKeys.contains(key) {
            if let v = reservation.details[key]?.nilIfBlank { out.append(Field(label: key, value: v)) }
        }
        return out
    }

    @ViewBuilder private var fieldsCard: some View {
        let rows = fields
        if !rows.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, field in
                    if index > 0 { Divider().padding(.leading, Theme.Spacing.m) }
                    fieldRow(field)
                }
            }
            .horizonCard()
        }
    }

    private func fieldRow(_ field: Field) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
            Text(field.label).font(.subheadline).foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            Text(field.value).font(.body).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if field.copyable {
                Button(copiedLabel == field.label ? "Copied" : "Copy",
                       systemImage: copiedLabel == field.label ? "checkmark" : "doc.on.doc") {
                    copy(field)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityLabel("Copy \(field.label.lowercased())")
            }
        }
        .padding(Theme.Spacing.m)
    }

    private func notesCard(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Notes").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Text(notes).font(.body).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }

    private var screenshotsCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Confirmation screenshots").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.s) {
                    ForEach(screenshots) { doc in
                        CachedStorageImage(path: doc.storagePath) { Color(.tertiarySystemFill) }
                            .scaledToFill()
                            .frame(width: 140, height: 180)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                            .accessibilityLabel(doc.displayName)
                    }
                }
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }

    private var actionsCard: some View {
        VStack(spacing: 0) {
            if let url = BookingFacts.directionsURL(for: reservation) {
                actionRow("Open in Maps", systemImage: "map") { openURL(url) }
                Divider().padding(.leading, Theme.Spacing.m)
            }
            if reservation.startAt != nil {
                actionRow("Add to Calendar", systemImage: "calendar.badge.plus") { Task { await addToCalendar() } }
                Divider().padding(.leading, Theme.Spacing.m)
            }
            if let onOpenTrip {
                actionRow("Open trip", systemImage: "airplane") { dismiss(); onOpenTrip() }
                Divider().padding(.leading, Theme.Spacing.m)
            }
            actionRow("Edit booking", systemImage: "pencil") { edit() }
            Divider().padding(.leading, Theme.Spacing.m)
            actionRow("Delete booking", systemImage: "trash", role: .destructive) { deleting = reservation }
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

    // MARK: Actions

    /// Hands the booking to the host, then closes (a root sheet closes only through `dismiss`);
    /// the host opens the editor from its sheet's `onDismiss`.
    private func edit() {
        onEdit()
        dismiss()
    }

    private func copy(_ field: Field) {
        UIPasteboard.general.string = field.value
        copiedLabel = field.label
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copiedLabel == field.label { copiedLabel = nil }
        }
    }

    private func addToCalendar() async {
        do {
            try await CalendarService.add(reservation: reservation, tripName: tripName)
            calendarIsError = false
            calendarMessage = "\(facts.title) was added to your calendar."
        } catch {
            calendarIsError = true
            calendarMessage = error.localizedDescription
        }
    }
}
