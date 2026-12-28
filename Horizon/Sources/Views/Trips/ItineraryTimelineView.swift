import SwiftUI

/// What the activity editor opens with — a new activity on a default date, or an
/// existing one (with its parent day row) to edit.
struct ItineraryEditContext: Identifiable {
    let id = UUID()
    let activity: ItineraryActivity?
    let fromDayID: UUID?
    let date: Date
    /// A new meal opens with "Breakfast: " already typed (the title convention, no new key).
    var initialTitle: String? = nil
}

/// Infers an activity type icon + color from its title, so existing activities
/// get sensible visuals with no extra data entry.
enum ItineraryStyle {
    static func on(_ title: String) -> (icon: String, color: Color) {
        let t = title.lowercased()
        func any(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
        if any(["flight", "fly", "airport", "depart", "arrive", "plane", "boarding"]) { return ("airplane", .blue) }
        if any(["drive", "road", "car ", "gas", "fuel", "parking"]) { return ("car.fill", .teal) }
        if any(["train", "rail"]) { return ("tram.fill", .teal) }
        if any(["ferry", "boat", "cruise"]) { return ("ferry.fill", .teal) }
        if any(["check-in", "check in", "checkin", "check-out", "checkout", "check out",
                "hotel", "lodging", "tent", "camp", "cabin", "airbnb", "room", "arrive at"]) { return ("bed.double.fill", .indigo) }
        if any(["breakfast", "brunch", "lunch", "dinner", "eat", "food", "restaurant",
                "cafe", "coffee", "meal", "drinks", "bar", "snack"]) { return ("fork.knife", .orange) }
        if any(["hike", "trail", "walk", "beach", "surf", "kayak", "swim", "explore",
                "sightsee", "tour", "visit", "museum", "park", "photo"]) { return ("figure.hiking", .green) }
        if any(["pack", "unpack", "load", "gear"]) { return ("bag.fill", .brown) }
        if any(["charge", "battery", "power"]) { return ("bolt.fill", .yellow) }
        return ("mappin.and.ellipse", Theme.Colors.brand)
    }
}

/// What an itinerary row can do. Closures, so a row never owns a presenter: `ItinerarySection`
/// owns the confirmation, `TripDetailView` owns the editor sheet.
struct ItineraryRowActions {
    var edit: (ItineraryRow, Date) -> Void
    var toggleDone: (ItineraryRow, Date) -> Void
    var moveToDay: (ItineraryRow, Date) -> Void
    var moveUp: (ItineraryRow, Date) -> Void
    var moveDown: (ItineraryRow, Date) -> Void
    /// `dayOffset` -1 = same as yesterday, +1 = same tomorrow.
    var copy: (ItineraryRow, Date, Int) -> Void
    var delete: (ItineraryRow) -> Void
    var addActivity: (Date) -> Void
    var addMeal: (Date, MealSlot) -> Void
}

/// One calendar day of the itinerary: "Day N" pill, date, Today pill, then its rows. A row is ONE
/// plain Button (open the editor) plus a context menu; the done checkbox is its own control beside it.
struct ItineraryDayTimeline: View {
    let plan: ItineraryDayPlan
    let dayNumber: Int?
    let isToday: Bool
    /// Dates this day's rows can move to (the trip's days), already without this day.
    let moveTargets: [ItineraryMoveTarget]
    let actions: ItineraryRowActions
    /// From the trip's cached forecast; nil = unknown, so no chip.
    var weather: DailyWeather?

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var timeWidth: CGFloat = 62

    init(plan: ItineraryDayPlan, dayNumber: Int?, isToday: Bool,
         moveTargets: [ItineraryMoveTarget], actions: ItineraryRowActions, weather: DailyWeather? = nil) {
        self.plan = plan; self.dayNumber = dayNumber; self.isToday = isToday
        self.moveTargets = moveTargets; self.actions = actions; self.weather = weather
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s + 4) {
            header

            if plan.rows.isEmpty {
                Text("Nothing planned yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(plan.rows.enumerated()), id: \.element.id) { idx, row in
                        if idx > 0 { Divider().padding(.leading, 44) }
                        rowView(row, index: idx)
                    }
                }
            }

            footer
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .horizonCard()
    }

    private var header: some View {
        FlowLayout(spacing: 8) {
            if let dayNumber { KindChip(.itinerary, "Day \(dayNumber)") }
            Text(plan.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                .font(.subheadline.weight(.semibold))
            if isToday { KindChip(.booking, "Today") }
            if let weather { DayWeatherChip(day: weather) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        HStack(spacing: Theme.Spacing.m) {
            Button { actions.addActivity(plan.date) } label: {
                Label("Activity", systemImage: "plus").frame(minHeight: 44)
            }
            Menu {
                ForEach(MealSlot.allCases) { slot in
                    Button(slot.label, systemImage: "fork.knife") { actions.addMeal(plan.date, slot) }
                }
            } label: {
                Label("Meal", systemImage: "fork.knife").frame(minHeight: 44)
            }
            Spacer(minLength: 0)
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.borderless)
        .tint(DataKind.itinerary.color)
    }

    // MARK: Row

    private func rowView(_ row: ItineraryRow, index: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            checkbox(row)
            Button { actions.edit(row, plan.date) } label: { rowContent(row) }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contextMenu { menu(row, index: index) }
                .accessibilityLabel(accessibilityText(row))
                .accessibilityHint("Opens the editor")
            // Visible entry point to the same actions the long-press menu has.
            Menu { menu(row, index: index) } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More actions")
        }
        .padding(.vertical, 6)
    }

    /// Booking rows with folded siblings have no checkbox: one tick can't mean two bookings.
    @ViewBuilder private func checkbox(_ row: ItineraryRow) -> some View {
        if row.folded.isEmpty {
            Button { actions.toggleDone(row, plan.date) } label: {
                Image(systemName: row.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(row.isDone ? DataKind.todo.color : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.isDone ? "Done" : "Not done")
            .accessibilityHint("Double-tap to change")
        } else {
            Color.clear.frame(width: 44, height: 1)
        }
    }

    @ViewBuilder private func rowContent(_ row: ItineraryRow) -> some View {
        let timed = ItineraryTime.display(row.activity.time)
        let timeText = Text(timed ?? "All day")
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(timed != nil ? DataKind.itinerary.color : Color.secondary)
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                timeText
                rowBody(row)
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                timeText.frame(width: timeWidth, alignment: .trailing).padding(.top, 8)
                rowBody(row)
            }
        }
    }

    private func rowBody(_ row: ItineraryRow) -> some View {
        let kind: DataKind = row.isFromBooking ? .booking : .itinerary
        let symbol = row.meal != nil ? "fork.knife" : ItineraryStyle.on(row.activity.title).icon
        let sameAs = ItineraryDisplay.isSameAsAnotherDay(row.activity.notes)
        return HStack(alignment: .top, spacing: 10) {
            KindIconTile(kind, symbol: symbol, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                if let meal = row.meal {
                    Text(meal.slot.label).font(.caption.weight(.semibold)).foregroundStyle(DataKind.itinerary.color)
                }
                Text(row.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(row.isDone ? Color.secondary : Color.primary)
                    .strikethrough(row.isDone)
                    .multilineTextAlignment(.leading)
                if sameAs, let notes = row.activity.notes?.nilIfBlank {
                    KindChip(.itinerary, notes, symbol: "arrow.triangle.2.circlepath")
                }
                if let loc = row.activity.locationName?.nilIfBlank {
                    Label(loc, systemImage: "mappin.and.ellipse")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if !sameAs, let notes = row.activity.notes?.nilIfBlank {
                    Text(notes).font(.caption2).foregroundStyle(.tertiary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func accessibilityText(_ row: ItineraryRow) -> String {
        let when = ItineraryTime.display(row.activity.time) ?? "All day"
        return "\(when), \(row.meal.map { "\($0.slot.label), " } ?? "")\(row.title)\(row.isDone ? ", done" : "")"
    }

    // MARK: Menu

    @ViewBuilder private func menu(_ row: ItineraryRow, index: Int) -> some View {
        Button("Edit", systemImage: "pencil") { actions.edit(row, plan.date) }
        if row.folded.isEmpty {
            Button(row.isDone ? "Mark not done" : "Mark done",
                   systemImage: row.isDone ? "circle" : "checkmark.circle") { actions.toggleDone(row, plan.date) }
        }
        // A booking's own check-in / check-out follows its booking, so it never moves or copies.
        if !row.isFromBooking {
            if !moveTargets.isEmpty {
                Menu("Move to day", systemImage: "calendar") {
                    ForEach(moveTargets) { target in
                        Button(target.label) { actions.moveToDay(row, target.date) }
                    }
                }
            }
            Button("Same as yesterday", systemImage: "arrow.uturn.backward") { actions.copy(row, plan.date, -1) }
            Button("Same tomorrow", systemImage: "arrow.uturn.forward") { actions.copy(row, plan.date, 1) }
        }
        if index > 0 { Button("Move up", systemImage: "arrow.up") { actions.moveUp(row, plan.date) } }
        if index < plan.rows.count - 1 { Button("Move down", systemImage: "arrow.down") { actions.moveDown(row, plan.date) } }
        Button("Delete", systemImage: "trash", role: .destructive) { actions.delete(row) }
    }
}

struct ItineraryMoveTarget: Identifiable {
    let date: Date
    let label: String
    var id: Date { date }
}

/// The whole Itinerary section: header, day cards, and the write paths. Every write goes through
/// the store's existing methods (`upsertActivity`, `reorderDay`, `deleteActivity`).
struct ItinerarySection: View {
    let store: TripDetailStore
    let trip: Trip
    /// Which forecast the day chips may show.
    let weatherTarget: WeatherTarget?
    /// Opens the activity editor (owned by `TripDetailView`, fold safe).
    let edit: (ItineraryEditContext) -> Void

    @State private var deleting: ItineraryRow?

    init(store: TripDetailStore, trip: Trip, weatherTarget: WeatherTarget?, edit: @escaping (ItineraryEditContext) -> Void) {
        self.store = store; self.trip = trip; self.weatherTarget = weatherTarget; self.edit = edit
    }

    private var plans: [ItineraryDayPlan] {
        ItineraryDisplay.plans(groups: store.itineraryTimeline, reservations: store.reservations,
                               tripStart: trip.departDate, tripEnd: trip.returnDate)
    }

    var body: some View {
        let plans = self.plans
        let todayKey = ItineraryDisplay.key(of: Date())
        let existing = plans.map(\.date)
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(kind: .itinerary, title: trip.kind.isTravel ? "Itinerary" : "Schedule", add: {
                edit(ItineraryEditContext(activity: nil, fromDayID: nil,
                                          date: trip.departDate ?? store.itineraryTimeline.first?.date ?? Date()))
            })

            if !store.hasItinerary {
                Text(trip.kind.isTravel ? "Plan a day-by-day schedule." : "Plan the schedule — when things happen.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding().horizonCard()
            } else {
                ForEach(plans) { plan in
                    ItineraryDayTimeline(
                        plan: plan,
                        dayNumber: ItineraryDisplay.dayNumber(of: plan.date, tripStart: trip.departDate),
                        isToday: plan.key == todayKey,
                        moveTargets: ItineraryDisplay.moveTargets(tripStart: trip.departDate, tripEnd: trip.returnDate,
                                                                  existing: existing, excluding: plan.date)
                            .map { ItineraryMoveTarget(date: $0, label: targetLabel($0)) },
                        actions: actions,
                        weather: DayWeather.day(for: plan.date, cache: trip.weatherCache, target: weatherTarget,
                                                depart: trip.departDate, return: trip.returnDate, now: Date()))
                }
            }
        }
        .confirmDelete(item: $deleting,
                       title: { "Delete \($0.title)?" },
                       message: { $0.folded.isEmpty ? "This can't be undone."
                                                    : "Removes all \($0.allEntries.count) rows. This can't be undone." }) { row in
            Task { for e in row.allEntries { await store.deleteActivity(id: e.activity.id, fromDayID: e.dayID) } }
        }
    }

    private func targetLabel(_ date: Date) -> String {
        let day = ItineraryDisplay.dayNumber(of: date, tripStart: trip.departDate).map { "Day \($0) · " } ?? ""
        return day + date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    private var actions: ItineraryRowActions {
        ItineraryRowActions(
            edit: { row, date in
                edit(ItineraryEditContext(activity: row.activity, fromDayID: row.entry.dayID, date: date))
            },
            toggleDone: { row, _ in
                // Flipped in place inside the store's write queue, so two quick ticks both land.
                Task { await store.setActivityDone(id: row.activity.id, done: nil) }
            },
            moveToDay: { row, target in
                var a = row.activity
                a.sort = nil   // joins the new day at the end of any manual order
                Task { await store.upsertActivity(a, onDate: target, fromDayID: row.entry.dayID) }
            },
            moveUp: { row, date in reorder(row, date: date, up: true) },
            moveDown: { row, date in reorder(row, date: date, up: false) },
            copy: { row, date, offset in
                let target = ItineraryDisplay.shifted(date, byDays: offset)
                let copy = ItineraryDisplay.copy(of: row.activity, dayOffset: offset)
                Task { await store.upsertActivity(copy, onDate: target, fromDayID: nil) }
            },
            delete: { deleting = $0 },
            addActivity: { date in edit(ItineraryEditContext(activity: nil, fromDayID: nil, date: date)) },
            addMeal: { date, slot in
                edit(ItineraryEditContext(activity: nil, fromDayID: nil, date: date, initialTitle: slot.titlePrefix))
            })
    }

    /// Swaps a row with its neighbour on screen through the store's reorder path (which stores
    /// explicit sort values and keeps the date in one row).
    private func reorder(_ row: ItineraryRow, date: Date, up: Bool) {
        guard let plan = plans.first(where: { $0.key == ItineraryDisplay.key(of: date) }),
              let i = plan.rows.firstIndex(where: { $0.id == row.id }) else { return }
        let j = up ? i - 1 : i + 1
        guard plan.rows.indices.contains(j) else { return }
        let other = plan.rows[j]
        // Up: this row goes before the one above it. Down: the one below goes before this row.
        let moving = up ? row : other
        let before = up ? other : row
        let ids = moving.allEntries.map { $0.activity.id.uuidString }
        let target = before.entry.id
        Task { await store.reorderDay(date: date, moving: ids, before: target) }
    }
}

/// Add / edit a single itinerary activity: a date + (optionally) a time, title,
/// location, and notes. Time is on by default — it's an itinerary. The store
/// places it on the right day automatically (find-or-create).
struct ItineraryActivityEditView: View {
    let store: TripDetailStore
    let activity: ItineraryActivity?
    let fromDayID: UUID?
    @Environment(\.dismiss) private var dismiss
    @Environment(FamilyStore.self) private var family

    @State private var title: String
    @State private var date: Date
    @State private var hasTime: Bool
    @State private var time: Date
    @State private var location: String
    @State private var notes: String
    @State private var costText: String
    /// A new activity keeps one id for this editor, so a retry can't add it twice.
    @State private var newID = UUID()
    @State private var confirmingDelete: ItineraryActivity?

    init(store: TripDetailStore, activity: ItineraryActivity?, fromDayID: UUID?, initialDate: Date,
         initialTitle: String? = nil) {
        self.store = store; self.activity = activity; self.fromDayID = fromDayID
        _title = State(initialValue: activity?.title ?? initialTitle ?? "")
        _date = State(initialValue: initialDate)
        let parsed = ItineraryTime.parse(activity?.time)
        // New activities default to timed (it's an itinerary); editing reflects
        // whatever the activity already had.
        _hasTime = State(initialValue: activity == nil ? true : (parsed != nil))
        let nine = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
        _time = State(initialValue: parsed ?? nine)
        _location = State(initialValue: activity?.locationName ?? "")
        _notes = State(initialValue: activity?.notes ?? "")
        _costText = State(initialValue: activity?.costCents.map { String(format: "%.2f", Double($0) / 100) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Activity (e.g. Check-in, Drive to site)", text: $title)
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                    Toggle("Set a time", isOn: $hasTime.animation())
                    if hasTime {
                        DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    }
                }
                Section {
                    TextField("Location (optional)", text: $location)
                    TextField("Notes (optional)", text: $notes, axis: .vertical).lineLimit(1...4)
                }
                Section {
                    TextField("Cost (USD, optional)", text: $costText)
                        #if !targetEnvironment(macCatalyst)
                        .keyboardType(.decimalPad)
                        #endif
                } footer: {
                    if !costText.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("Adds this to the trip's Money ledger as an Activities expense.")
                    }
                }
                if activity != nil, let dayID = fromDayID, let existing = activity {
                    Section {
                        Button("Delete activity", role: .destructive) { confirmingDelete = existing }
                    }
                }
            }
            .confirmDelete(item: $confirmingDelete,
                           title: { "Delete \"\($0.title)\"?" },
                           message: { _ in "This can't be undone." }) { existing in
                if let dayID = fromDayID {
                    Task { if await store.deleteActivity(id: existing.id, fromDayID: dayID) { dismiss() } }
                }
            }
            .navigationTitle(activity == nil ? "New Activity" : "Edit Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") { Task { await save() } }.horizonToolbarLabel()
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func save() async {
        let cents = Double(costText.replacingOccurrences(of: ",", with: "")).map { Int(($0 * 100).rounded()) }
        // Edit the row as opened, so every key the form doesn't show (unknown ones too) survives.
        var updated = activity ?? ItineraryActivity(id: newID, title: "")
        updated.time = hasTime ? ItineraryTime.format(time) : nil
        updated.title = title.trimmingCharacters(in: .whitespaces)
        updated.locationName = location.nilIfBlank
        updated.notes = notes.nilIfBlank
        updated.costCents = cents
        guard await store.upsertActivity(updated, onDate: date, fromDayID: fromDayID) else { return }
        await store.syncActivityExpense(updated, onDate: date, payer: family.currentMember?.id)
        dismiss()
    }
}
