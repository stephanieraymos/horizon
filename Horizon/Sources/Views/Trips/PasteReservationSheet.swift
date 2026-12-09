import SwiftUI

/// Paste a confirmation email/text and turn it into one or more prefilled
/// reservations — types, dates, confirmation, flight legs, and hotel check-in/
/// out are inferred. A single result opens the editor for review; multiple
/// (e.g. outbound + return flights) are listed to add in one tap.
///
/// "Draft with AI" (horizon#17) sends the text to `parse-reservation` instead and
/// lists each booking it found as a suggestion. Nothing is confirmed until she
/// ticks it, and only confirmed suggestions go to `onImportMany`.
struct PasteReservationSheet: View {
    let familyID: UUID
    let tripID: UUID
    /// The trip's dates, sent with the text so a date written without a year can be placed.
    var tripStart: Date? = nil
    var tripEnd: Date? = nil
    /// Open the editor for a single detected reservation.
    let onReview: (Reservation) -> Void
    /// Save several detected reservations at once; returns the ones that failed.
    let onImportMany: ([Reservation]) async -> [Reservation]

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var detected: [Reservation] = []
    @State private var isImporting = false
    @State private var didScan = false
    @State private var review = ReservationDraftReview()
    @State private var didDraft = false
    @State private var isDrafting = false
    @State private var draftError: ReservationDraftError?
    #if DEBUG
    /// Debug-only screenshot hook: the review screen with sample drafts, no network.
    var debugStubReview: ReservationDraftReview?
    #endif

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("Paste your confirmation email or booking details here…")
                                    .foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                    if UIPasteboard.general.hasStrings {
                        Button("Paste from clipboard", systemImage: "doc.on.clipboard") {
                            text = UIPasteboard.general.string ?? ""
                            didScan = false
                            didDraft = false
                        }
                    }
                    if !didDraft {
                        Button {
                            Task { await draftWithAI() }
                        } label: {
                            HStack {
                                Label("Draft with AI", systemImage: "sparkles")
                                if isDrafting { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(isDrafting || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } footer: {
                    Text("Scan fills in what it recognizes — flight legs, hotel dates, confirmation code. Draft with AI reads the text more fully and suggests each booking for you to confirm.")
                }

                if let draftError {
                    Section {
                        Label(draftError.localizedDescription, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }

                if didDraft {
                    draftSections
                } else if didScan {
                    if detected.isEmpty {
                        Section { Text("Couldn't detect a booking. Try adding it manually.").foregroundStyle(.secondary) }
                    } else if detected.count > 1 {
                        Section("Detected \(detected.count)") {
                            ForEach(detected) { r in
                                HStack(spacing: 12) {
                                    Image(systemName: r.type.systemImage).foregroundStyle(Theme.Colors.brand).frame(width: 24)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(r.title.isEmpty ? r.type.label : r.title).font(.subheadline.weight(.medium))
                                        if let start = r.startAt {
                                            Text(start, format: .dateTime.month(.abbreviated).day().hour().minute())
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Paste Confirmation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    if didDraft {
                        Button(review.confirmedCount > 0 ? "Add \(review.confirmedCount)" : "Add",
                               systemImage: "checkmark") { addConfirmed() }
                            .horizonToolbarLabel()
                            .disabled(isImporting || review.confirmedCount == 0)
                    } else if didScan && detected.count > 1 {
                        Button("Add \(detected.count)", systemImage: "checkmark") {
                            isImporting = true
                            Task {
                                let failed = await onImportMany(detected)
                                isImporting = false
                                // Only what didn't save stays, ready to retry.
                                if failed.isEmpty { dismiss() } else { detected = failed }
                            }
                        }.horizonToolbarLabel()
                            .disabled(isImporting)
                    } else if didScan && detected.count == 1 {
                        Button("Review") { let r = detected[0]; dismiss(); onReview(r) }
                    } else {
                        Button("Scan") { scan() }
                            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            #if DEBUG
            .onAppear {
                if let debugStubReview, !didDraft { review = debugStubReview; didDraft = true }
            }
            #endif
        }
    }

    // MARK: - AI drafts (horizon#17)

    @ViewBuilder private var draftSections: some View {
        if review.items.isEmpty {
            Section { Text("No bookings found in that text. Try Scan, or add it manually.").foregroundStyle(.secondary) }
        } else {
            Section {
                Label("Suggested by AI. Check each one and tick the ones to add. Anything not in your text is left blank, and prices are never filled in.",
                      systemImage: "sparkles")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach($review.items) { $item in
                ReservationDraftRow(item: $item)
            }
        }
    }

    private func draftWithAI() async {
        isDrafting = true
        draftError = nil
        defer { isDrafting = false }
        do {
            let drafts = try await ReservationDrafter.draft(text: text, tripStart: tripStart, tripEnd: tripEnd)
            review = ReservationDraftReview(drafts: drafts, familyID: familyID, tripID: tripID)
            didDraft = true
        } catch let error as ReservationDraftError {
            draftError = error
        } catch {
            draftError = .failed
        }
    }

    private func addConfirmed() {
        let confirmed = review.confirmedReservations
        guard !confirmed.isEmpty else { return }
        isImporting = true
        Task {
            let failed = await onImportMany(confirmed)
            isImporting = false
            review.removeSaved(failed: failed)
            // Done once nothing she confirmed is left unsaved; unticked suggestions are dropped.
            if failed.isEmpty { dismiss() }
        }
    }

    private func scan() {
        detected = ReservationParser.detectAll(text).map { d in
            var r = Reservation(familyID: familyID, tripID: tripID, type: d.type)
            r.confirmationNumber = d.confirmation
            r.startAt = d.startAt
            r.endAt = d.endAt
            r.details = d.details
            if let title = d.title { r.title = title }
            return r
        }
        didScan = true
    }
}

/// One AI suggestion: an "AI suggested" badge, a confirm toggle, editable title
/// and confirmation code, and the rest shown read-only. A field the text did
/// not state reads "Not in text" and is saved blank.
private struct ReservationDraftRow: View {
    @Binding var item: ReservationDraftReview.Item

    var body: some View {
        Section {
            Toggle(isOn: $item.isConfirmed) {
                HStack(spacing: 10) {
                    Image(systemName: item.reservation.type.systemImage)
                        .foregroundStyle(Theme.Colors.brand).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.reservation.type.label).font(.subheadline.weight(.semibold))
                        // One Text, so the badge never splits into an icon capsule and a text capsule.
                        Text("\(Image(systemName: "sparkles")) AI suggested")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.Colors.brandAmber)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.Colors.brandAmber.opacity(0.14), in: Capsule())
                    }
                }
            }
            TextField("Title", text: $item.reservation.title)
            TextField("Confirmation #", text: confirmation)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            field(item.reservation.type.startLabel, date: item.reservation.startAt)
            field(item.reservation.type.endLabel, date: item.reservation.endAt)
            ForEach(item.reservation.type.detailFields, id: \.key) { f in
                field(f.label, text: item.reservation.details[f.key])
            }
            field("Address", text: item.reservation.address)
        }
        .opacity(item.isConfirmed ? 1 : 0.85)
    }

    private var confirmation: Binding<String> {
        Binding(get: { item.reservation.confirmationNumber ?? "" },
                set: { item.reservation.confirmationNumber = $0.nilIfBlank })
    }

    private func field(_ label: String, text: String?) -> some View {
        LabeledContent(label) {
            if let text { Text(text) } else { Text("Not in text").foregroundStyle(.tertiary) }
        }
    }

    private func field(_ label: String, date: Date?) -> some View {
        LabeledContent(label) {
            if let date, Calendar.current.startOfDay(for: date) == date {
                // A date with no stated time is stored at midnight; don't show a made-up time.
                Text(date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
            } else if let date {
                Text(date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
            } else {
                Text("Not in text").foregroundStyle(.tertiary)
            }
        }
    }
}
