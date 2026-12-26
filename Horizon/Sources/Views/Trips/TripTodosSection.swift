import SwiftUI
import AppShellKit

/// Pre-trip to-dos — tasks with optional due dates (book rental, renew
/// passport, arrange pet sitter), separate from the packing list.
struct TripTodosSection: View {
    let store: TripDetailStore
    let familyID: UUID
    var kind: PlanKind = .trip
    @Environment(FamilyStore.self) private var family

    @State private var showAdd = false
    @State private var editing: TripTodo?
    @State private var deleting: TripTodo?
    // Per-trip so collapsing one trip's to-dos doesn't collapse them all.
    @AppStorage private var collapsed: Bool

    init(store: TripDetailStore, familyID: UUID, kind: PlanKind = .trip) {
        self.store = store
        self.familyID = familyID
        self.kind = kind
        _collapsed = AppStorage(wrappedValue: false, "trip.checklist.collapsed.\(store.tripID.uuidString)")
    }

    private var remaining: Int { store.todos.filter { !$0.done }.count }

    private var meta: String? {
        if store.todos.isEmpty { return nil }
        return remaining == 0 ? "All done" : "\(remaining) left"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                SectionHeader(kind: .todo, title: "To-dos", meta: meta, add: { showAdd = true })
                Button { withAnimation(.snappy) { collapsed.toggle() } } label: {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(collapsed ? "Show to-dos" : "Hide to-dos")
            }

            if !collapsed {
                if store.todos.isEmpty {
                    Text(kind.isTravel
                         ? "Add pre-trip to-dos: book the rental, renew passports, arrange a sitter."
                         : "Add to-dos: book the venue, order the cake, send the invites.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(TodoModel.sorted(store.todos)) { todo in
                            TodoRow(todo: todo,
                                    onToggle: { Task { await store.toggleTodo(todo) } },
                                    onEdit: { editing = todo })
                                .contextMenu {
                                    Button("Edit", systemImage: "pencil") { editing = todo }
                                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = todo }
                                }
                        }
                    }
                }
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
        .foldSafeSheet(isPresented: $showAdd) {
            TodoAddView(store: store, familyID: familyID, existing: nil)
        }
        .foldSafeSheet(item: $editing) { todo in
            TodoAddView(store: store, familyID: familyID, existing: todo)
        }
        .confirmDelete(item: $deleting, title: { "Delete \"\($0.title)\"?" }) { todo in
            Task { await store.deleteTodo(todo) }
        }
    }
}

private struct TodoRow: View {
    let todo: TripTodo
    let onToggle: () -> Void
    let onEdit: () -> Void
    @Environment(FamilyStore.self) private var family

    private var overdue: Bool { TodoModel.isOverdue(due: todo.dueDate, done: todo.done) }

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            KindCheckbox(kind: .todo, isOn: todo.done, label: todo.title,
                         onValue: "Done", offValue: "Not done", action: onToggle)
            Button(action: onEdit) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(todo.title)
                            .strikethrough(todo.done)
                            .foregroundStyle(todo.done ? .secondary : FamilyPalette.ink)
                        if let due = todo.dueDate {
                            Label {
                                Text((overdue ? "Overdue, " : "Due ") + due.formatted(.dateTime.month(.abbreviated).day().year()))
                            } icon: {
                                Image(systemName: overdue ? "exclamationmark.circle.fill" : "calendar")
                            }
                            .font(.caption)
                            .foregroundStyle(overdue ? Color.red : DataKind.todo.color)
                        }
                        if let by = todo.createdBy, let name = family.memberName(userID: by) {
                            Text("Added by \(name)").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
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
                            // Preserve done/sort/createdBy when editing; upsert by id.
                            let todo = TripTodo(id: existing?.id ?? UUID(),
                                                tripID: store.tripID, familyID: familyID,
                                                title: title.trimmingCharacters(in: .whitespaces),
                                                done: existing?.done ?? false,
                                                dueDate: hasDue ? due : nil,
                                                sort: existing?.sort ?? store.todos.count,
                                                createdBy: existing?.createdBy ?? family.currentMember?.userID)
                            // A failed save brings Save back (T-89); success dismisses.
                            Task {
                                if await SaveFlow.run(setSaving: { isSaving = $0 }, { await store.saveTodo(todo) }) {
                                    dismiss()
                                }
                            }
                        }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }
}
