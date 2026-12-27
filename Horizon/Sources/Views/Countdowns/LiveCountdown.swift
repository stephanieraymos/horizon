import SwiftUI
import AppShellKit

/// Days · hours · minutes · seconds to `target`, ticking once a second. Shared
/// by a countdown's detail screen and a plan's detail header.
///
/// Without a set time the target is the start of the day, and the caption says
/// so — the number is only as exact as the time behind it.
struct LiveCountdown: View {
    let target: Date
    var tint: Color = Theme.Colors.brand
    /// False when no time is set, so the caption can say it's counting to midnight.
    var hasExactTime: Bool
    /// Whether the viewer can set a time — no point telling them to otherwise.
    var canSetTime = true

    var body: some View {
        TimelineView(.periodic(from: CountdownTick.origin, by: 1)) { context in
            let now = context.date
            VStack(spacing: 10) {
                if target > now {
                    // The clock she pointed at (2026-09-14): big digit groups split
                    // by colons, tiny unit letters underneath — "06:15:27:54".
                    ClockDigits(parts: Self.parts(from: now, to: target), size: 44,
                                colon: tint.opacity(0.7))
                    Text(hasExactTime
                         ? "Until \(target.formatted(date: .abbreviated, time: .shortened))"
                         : "Until the start of \(target.formatted(date: .abbreviated, time: .omitted))"
                           + (canSetTime ? " — set a time to count to the minute" : ""))
                        .font(.caption)
                        .foregroundStyle(FamilyPalette.inkSecondary)
                        .multilineTextAlignment(.center)
                } else if Calendar.current.isDate(target, inSameDayAs: now) {
                    Label("Today", systemImage: "sparkles")
                        .font(.system(.title, design: .rounded).weight(.bold))
                        .foregroundStyle(tint)
                    if hasExactTime {
                        Text("Started \(target.formatted(date: .omitted, time: .shortened))")
                            .font(.caption).foregroundStyle(FamilyPalette.inkSecondary)
                    }
                } else {
                    Text(Self.pastWording(target, now: now))
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                        .foregroundStyle(FamilyPalette.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 12)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(tint.opacity(0.18)))
    }

    struct Parts: Equatable { var days, hours, minutes, seconds: Int }

    /// Calendar-aware split, so a daylight-saving change doesn't show "23 hours"
    /// the night the clocks move.
    /// "Yesterday" / "N days ago" for a target on an earlier day (shared wording).
    static func pastWording(_ target: Date, now: Date) -> String {
        let cal = Calendar.current
        return CountdownWording.describe(today: CountdownWording.ordinal(of: now, calendar: cal),
                                         start: CountdownWording.ordinal(of: target, calendar: cal)).text
    }

    static func parts(from now: Date, to target: Date) -> Parts {
        let c = Calendar.current.dateComponents([.day, .hour, .minute, .second], from: now, to: target)
        return Parts(days: max(c.day ?? 0, 0), hours: max(c.hour ?? 0, 0),
                     minutes: max(c.minute ?? 0, 0), seconds: max(c.second ?? 0, 0))
    }

}

/// Pick an exact time, or clear it back to all day.
struct TimeOfDaySheet: View {
    let title: String
    let current: String?
    /// False keeps the sheet and the picked time up (the caller reports why).
    let onSave: (String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false
    @State private var time: Date

    init(title: String, current: String?, onSave: @escaping (String?) async -> Bool) {
        self.title = title
        self.current = current
        self.onSave = onSave
        _time = State(initialValue: TimeOfDay.pickerDate(current))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                } footer: {
                    Text("The countdown ticks to this exact time. Without one it counts to the start of the day.")
                }
                if current != nil {
                    Section {
                        Button("Remove time (all day)", role: .destructive) {
                            commit(nil)
                        }
                        .disabled(isSaving)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") { commit(TimeOfDay.string(from: time)) }.horizonToolbarLabel()
                        .disabled(isSaving)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func commit(_ value: String?) {
        isSaving = true
        Task {
            let ok = await onSave(value)
            isSaving = false
            if ok { dismiss() }
        }
    }
}

/// Write or edit a countdown's note.
struct CountdownNoteSheet: View {
    let title: String
    let current: String?
    let onSave: (String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false
    @State private var text: String
    @FocusState private var focused: Bool

    init(title: String, current: String?, onSave: @escaping (String?) async -> Bool) {
        self.title = title
        self.current = current
        self.onSave = onSave
        _text = State(initialValue: current ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Anything to remember — tickets, who's coming, what to bring…",
                              text: $text, axis: .vertical)
                        .lineLimit(4...14)
                        .focused($focused)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        isSaving = true
                        Task {
                            let ok = await onSave(text)
                            isSaving = false
                            if ok { dismiss() }
                        }
                    }.horizonToolbarLabel()
                        .disabled(isSaving)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }
}
