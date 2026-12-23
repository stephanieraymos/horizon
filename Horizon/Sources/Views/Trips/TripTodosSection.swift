import SwiftUI

/// Pre-trip checklist — tasks with optional due dates (book rental, renew
/// passport, arrange pet sitter), separate from the packing list.
struct TripTodosSection: View {
    let store: TripDetailStore
    let familyID: UUID
    var kind: PlanKind = .trip
    @Environment(FamilyStore.self) private var family

    @State private var showAdd = false
    @State private var editing: TripTodo?
    // Per-trip so collapsing one trip's checklist doesn't collapse them all.
    @AppStorage private var collapsed: Bool

    init(store: TripDetailStore, familyID: UUID, kind: PlanKind = .trip) {
        self.store = store
        self.familyID = familyID
        self.kind = kind
        _collapsed = AppStorage(wrappedValue: false, "trip.checklist.collapsed.\(store.tripID.uuidString)")
    }

    private var remaining: Int { store.todos.filter { !$0.done }.count }

    /// Undone items first, each block sorted by due date ascending (undated last);
    /// checked items sink to the bottom.
    private var sortedTodos: [TripTodo] {
        store.todos.sorted { a, b in
            if a.done != b.done { return !a.done }
            let da = a.dueDate ?? .distantFuture
            let db = b.dueDate ?? .distantFuture
            if da != db { return da < db }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { withAnimation(.snappy) { collapsed.toggle() } } label: {
                    HStack(spacing: 6) {
                        Text("Checklist").font(.title3.bold())
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                if !store.todos.isEmpty {
                    Text("\(remaining) left")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                Spacer()
                Button { showAdd = true } label: {
                    Image(systemName: "plus.circle.fill").font(.title3)
                }
                .accessibilityLabel("Add to-do")
                .tint(Theme.Colors.brand)
            }

            if !collapsed {
                if store.todos.isEmpty {
                    Text(kind.isTravel
                         ? "Add pre-trip to-dos — book the rental, renew passports, arrange a sitter."
                         : "Add to-dos — book the venue, order the cake, send the invites.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding().background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                } else {
                    ForEach(sortedTodos) { todo in
                        TodoRow(todo: todo,
                                onToggle: { Task { await store.toggleTodo(todo) } },
                                onEdit: { editing = todo })
                            .contextMenu {
                                Button("Edit") { editing = todo }
                                Button("Delete", role: .destructive) { Task { await store.deleteTodo(todo) } }
                            }
                    }
                }
            }
        }
        .foldSafeSheet(isPresented: $showAdd) {
            TodoAddView(store: store, familyID: familyID, existing: nil)
        }
        .foldSafeSheet(item: $editing) { todo in
            TodoAddView(store: store, familyID: familyID, existing: todo)
        }
    }
}

private struct TodoRow: View {
    let todo: TripTodo
    let onToggle: () -> Void
    let onEdit: () -> Void
    @Environment(FamilyStore.self) private var family

    private var overdue: Bool {
        guard let due = todo.dueDate, !todo.done else { return false }
        return Calendar.current.startOfDay(for: due) < Calendar.current.startOfDay(for: Date())
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: todo.done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(todo.done ? Theme.Colors.brand : .secondary)
            }
            .buttonStyle(.plain)

            Button(action: onEdit) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(todo.title)
                            .strikethrough(todo.done)
                            .foregroundStyle(todo.done ? .secondary : .primary)
                        if let due = todo.dueDate {
                            Text(due, format: .dateTime.month(.abbreviated).day().year())
                                .font(.caption)
                                .foregroundStyle(overdue ? .red : .secondary)
                        }
                        if let by = todo.createdBy, let name = family.memberName(userID: by) {
                            Text("Added by \(name)").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                    if overdue {
                        Text("Overdue").font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.red.opacity(0.12), in: Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 3)
    }
}

private struct TodoAddView: View {
    let store: TripDetailStore
    let familyID: UUID
    let existing: TripTodo?
    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var hasDue: Bool
    @State private var due: Date
    @State private var isSaving = false

    init(store: TripDetailStore, familyID: UUID, existing: TripTodo?) {
        self.store = store; self.familyID = familyID; self.existing = existing
        _title = State(initialValue: existing?.title ?? "")
        _hasDue = State(initialValue: existing?.dueDate != nil)
        _due = State(initialValue: existing?.dueDate ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Task (e.g. Book rental car)", text: $title)
                Section {
                    Toggle("Due date", isOn: $hasDue)
                    if hasDue {
                        DatePicker("Due", selection: $due, displayedComponents: .date)
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Task" : "Edit Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(existing == nil ? "Add" : "Save") {
                            isSaving = true
                            // Preserve done/sort/createdBy when editing; upsert by id.
                            let todo = TripTodo(id: existing?.id ?? UUID(),
                                                tripID: store.tripID, familyID: familyID,
                                                title: title.trimmingCharacters(in: .whitespaces),
                                                done: existing?.done ?? false,
                                                dueDate: hasDue ? due : nil,
                                                sort: existing?.sort ?? store.todos.count,
                                                createdBy: existing?.createdBy ?? family.currentMember?.userID)
                            Task { if await store.saveTodo(todo) { dismiss() } }
                        }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }
}
