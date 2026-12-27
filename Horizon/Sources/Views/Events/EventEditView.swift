import SwiftUI

struct EventEditView: View {
    let existing: FamilyEvent?
    /// Seed a NEW event (existing == nil) from a tapped countdown.
    var prefillTitle: String? = nil
    var prefillDate: Date? = nil

    @Environment(EventsStore.self) private var events
    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var eventType: String = FamilyEventType.other.rawValue
    @State private var eventDate: Date = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()
    @State private var isAnnual: Bool = false
    @State private var hasTime = false
    @State private var time: Date = TimeOfDay.pickerDate(nil)
    @State private var description: String = ""
    @State private var emoji: String = ""
    @State private var selectedMembers: Set<String> = []
    @State private var isSaving = false
    @State private var confirmingDelete: FamilyEvent?

    // Was "New Date" / "Edit Date" — the same word as the Dates tab (date nights),
    // for a screen that edits countdowns.
    private var navTitle: String { existing == nil ? "New Countdown" : "Edit Countdown" }

    /// Countdown types, plus the row's own type if it's a legacy one (Vacation,
    /// Outing…) so opening an old row never silently changes its type.
    private var pickerTypes: [String] {
        var types = FamilyEventType.countdownTypes.map(\.rawValue)
        if !types.contains(eventType) { types.append(eventType) }
        return types
    }

    /// Whether the selected type auto-repeats every year (birthday / anniversary).
    private var isAnnualType: Bool {
        FamilyEventType.annualTypes.contains(eventType)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Countdown") {
                    TextField("What are you counting down to?", text: $title)
                    Picker("Type", selection: $eventType) {
                        ForEach(pickerTypes, id: \.self) { t in
                            Text(t).tag(t)
                        }
                    }
                    .onChange(of: eventType) { _, newType in
                        // Auto-enable is_annual for birthday / anniversary
                        if FamilyEventType.annualTypes.contains(newType) {
                            isAnnual = true
                        }
                    }
                    TextField("Emoji (optional)", text: $emoji)
                        .textInputAutocapitalization(.never)
                }

                Section {
                    // Show full date (including year) so birthdays can capture birth year
                    DatePicker("Date", selection: $eventDate, displayedComponents: .date)
                    Toggle("Set a time", isOn: $hasTime.animation())
                    if hasTime {
                        DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    }
                    Toggle("Repeats every year", isOn: $isAnnual)
                } header: {
                    Text("When")
                } footer: {
                    if isAnnual {
                        if isAnnualType {
                            Text("The event date's year is used to calculate ages / anniversaries. The countdown always shows the next upcoming occurrence.")
                        } else {
                            Text("The countdown will always show the next upcoming occurrence of this date.")
                        }
                    }
                }

                Section("Who's involved") {
                    if family.members.isEmpty {
                        Text("No family members loaded").foregroundStyle(.secondary)
                    } else {
                        ForEach(family.members.filter { $0.role != .none }) { member in
                            Toggle(member.name, isOn: Binding(
                                get: { selectedMembers.contains(member.name) },
                                set: { isOn in
                                    if isOn { selectedMembers.insert(member.name) }
                                    else { selectedMembers.remove(member.name) }
                                }
                            ))
                        }
                    }
                }

                // Same `description` column as ever — "Note" is what she calls it.
                Section("Note") {
                    TextField("Add a note", text: $description, axis: .vertical)
                        .lineLimit(2...6)
                }

                if existing != nil {
                    Section {
                        Button("Delete countdown", role: .destructive) { confirmingDelete = existing }
                    }
                }
            }
            .confirmDelete(item: $confirmingDelete,
                           title: { "Delete \"\($0.title)\"?" },
                           message: { _ in "This countdown is removed for everyone in the family." },
                           confirmLabel: "Delete countdown") { event in
                Task { if await events.delete(event) { dismiss() } }
            }
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel()
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving { ProgressView() } else { Text("Save") }
                    }
                    .disabled(isSaving || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .onAppear { prefill() }
    }

    private func prefill() {
        Task { await family.refreshIfStale() }
        guard let existing else {
            if let prefillTitle { title = prefillTitle }
            if let prefillDate { eventDate = prefillDate }
            return
        }
        title           = existing.title
        eventType       = existing.eventType ?? FamilyEventType.other.rawValue
        eventDate       = existing.eventDate
        isAnnual        = existing.isAnnual
        hasTime         = TimeOfDay.components(existing.eventTime) != nil
        time            = TimeOfDay.pickerDate(existing.eventTime)
        description     = existing.description ?? ""
        emoji           = existing.emoji ?? ""
        selectedMembers = Set(existing.members ?? [])
    }

    private func save() async {
        guard let familyID = family.familyID else { return }
        isSaving = true
        let ok = await events.upsert(
            id: existing?.id,
            familyID: familyID,
            title: title.trimmingCharacters(in: .whitespaces),
            eventType: eventType,
            eventDate: eventDate,
            eventTime: hasTime ? TimeOfDay.string(from: time) : nil,
            isAnnual: isAnnual,
            description: description,
            emoji: emoji,
            members: selectedMembers.isEmpty ? nil : Array(selectedMembers).sorted(),
            tripID: existing?.tripID,
            createdBy: existing?.createdBy ?? family.currentMember?.userID
        )
        isSaving = false
        if ok { dismiss() }
    }
}
