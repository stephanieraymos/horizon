import SwiftUI
import DuoKit

/// Notes is presented as a sheet from Home (not a tab), but on regular width the
/// sheet itself is spacious enough to earn a real list↔detail split rather than a
/// list that pushes to a full-screen editor sheet-on-a-sheet.
struct NotesTabView: View {
    @Environment(TravelNotesStore.self) private var store
    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// Held by MainTabView so the open note survives a fold (horizon#9).
    @Environment(ShellContinuity.self) private var continuity
    private var editing: TravelNote? {
        get { continuity.openNote }
        nonmutating set { continuity.setOpenNote(newValue) }
    }
    private var editingBinding: Binding<TravelNote?> {
        Binding(get: { continuity.openNote }, set: { continuity.setOpenNote($0) })
    }

    /// iPad/Split-View/the Duo's inner display — the same check AppShellKit uses
    /// to decide sidebar vs. tab bar.
    private var isRegularWidth: Bool {
        DuoDisplay.isInnerDisplay(horizontal: horizontalSizeClass, vertical: verticalSizeClass)
    }

    var body: some View {
        Group {
            if isRegularWidth {
                NavigationSplitView {
                    listColumn
                } detail: {
                    if let note = editing {
                        TravelNoteEditorView(note: note, embedded: true,
                                             restoring: continuity.noteDraft(for: note.id)) { editing = nil }
                            // A fresh id per note so the editor's @State (title,
                            // blocks, tags) resets when the selection changes
                            // instead of carrying the previous note's draft over.
                            .id(note.id)
                    } else {
                        ContentUnavailableView(
                            "Select a note",
                            systemImage: "note.text",
                            description: Text("Choose a note from the list, or create a new one."))
                    }
                }
            } else {
                NavigationStack {
                    listColumn
                        .sheet(item: editingBinding) {
                            TravelNoteEditorView(note: $0, restoring: continuity.noteDraft(for: $0.id))
                        }
                }
            }
        }
    }

    private var listColumn: some View {
        Group {
            if store.notes.isEmpty {
                ContentUnavailableView {
                    Label("No notes yet", systemImage: "note.text")
                } description: {
                    Text("Jot travel wisdom, road-trip tips, or anything worth remembering — like \u{201C}never stop in San Fernando.\u{201D}")
                } actions: {
                    Button("New note") { newNote() }.buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    ForEach(store.notes) { note in
                        Button { editing = note } label: { NoteRow(note: note) }
                            .buttonStyle(.plain)
                            .listRowBackground(isRegularWidth && editing?.id == note.id
                                                ? Theme.Colors.brand.opacity(0.12) : Color.clear)
                    }
                    .onDelete { idx in
                        let items = idx.map { store.notes[$0] }
                        Task { for i in items { await store.delete(i) } }
                    }
                }
            }
        }
        .navigationTitle("Notes")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel() }
            ToolbarItem(placement: .primaryAction) {
                Button("New Note", systemImage: "plus") { newNote() }
            }
        }
        .refreshable { await store.load(joining: false) }
    }

    private func newNote() {
        guard let fid = family.familyID else { return }
        editing = TravelNote(familyID: fid)
    }
}

private struct NoteRow: View {
    let note: TravelNote

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(note.title.nilIfBlank ?? "Untitled note").font(.headline)
            if let preview = note.preview?.nilIfBlank {
                Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            if !note.tags.isEmpty {
                Text(note.tags.map { "#\($0)" }.joined(separator: " "))
                    .font(.caption).foregroundStyle(Theme.Colors.brand)
            }
        }
        .padding(.vertical, 2)
    }
}

struct TravelNoteEditorView: View {
    @Environment(TravelNotesStore.self) private var store
    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss
    /// Holds her unsaved edits, so the editor a fold rebuilds starts from them
    /// (horizon#9). Optional: the editor also works outside MainTabView.
    @Environment(ShellContinuity.self) private var continuity: ShellContinuity?

    @State private var draft: TravelNote
    @State private var blocks: [ContentBlock]
    @State private var tagsText: String

    /// True when hosted inline as a NavigationSplitView detail column (regular
    /// width) rather than presented as its own sheet. Inline, there's no sheet to
    /// Cancel and no `dismiss()` to call — Save (the only exit) reports back via
    /// `onClose` so the caller can clear its selection instead.
    private var embedded: Bool
    private var onClose: (() -> Void)?

    init(note: TravelNote, embedded: Bool = false, restoring saved: NoteDraft? = nil,
         onClose: (() -> Void)? = nil) {
        let start = saved?.note.id == note.id ? saved : nil
        _draft = State(initialValue: start?.note ?? note)
        _blocks = State(initialValue: start?.blocks ?? note.content)
        _tagsText = State(initialValue: start?.tagsText ?? note.tags.joined(separator: ", "))
        self.embedded = embedded
        self.onClose = onClose
    }

    var body: some View {
        Group {
            if embedded {
                editor
            } else {
                NavigationStack { editor }
            }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Note title", text: $draft.title).font(.title2.bold())
                TextField("Tags (comma separated)", text: $tagsText)
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.top, 12)
            Divider().padding(.top, 8)
            BlockDocumentEditor(blocks: $blocks)
        }
        // Readable width: a note is a text document, not a form that should
        // stretch to a 13" iPad's full width.
        .frame(maxWidth: 672)
        .frame(maxWidth: .infinity)
        .navigationTitle("Note")
        #if !targetEnvironment(macCatalyst)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { continuity?.noteDraft = nil; dismiss() }.horizonToolbarLabel()
                }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Save", systemImage: "checkmark") { Task { await save() } }.horizonToolbarLabel() }
        }
        .onChange(of: draft.title) { keepDraft() }
        .onChange(of: tagsText) { keepDraft() }
        .onChange(of: blocks) { keepDraft() }
    }

    private func keepDraft() {
        continuity?.noteDraft = NoteDraft(note: draft, blocks: blocks, tagsText: tagsText)
    }

    private func save() async {
        draft.content = BlockDocumentEditor.cleaned(blocks)
        draft.tags = tagsText.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if draft.createdBy == nil { draft.createdBy = family.currentMember?.id }
        // A failed save keeps the editor and its draft up (the store reports why).
        guard await store.save(draft) else { return }
        continuity?.noteDraft = nil
        if embedded { onClose?() } else { dismiss() }
    }
}

/// Rich-text notes for a single trip (fam_trips.notes_content). The column is
/// shared with Carousel: the editor reads it fresh on open, saves only through
/// the `updated_at` guard, and never edits a copy it couldn't read.
struct TripNotesEditorView: View {
    let trip: Trip
    @Environment(TripsStore.self) private var trips
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable { case loading, ready, unreadable, loadFailed(String) }

    /// The server version a "notes changed elsewhere" alert offers.
    struct Conflict { let theirs: [ContentBlock]; let token: String }

    @State private var phase: Phase = .loading
    @State private var blocks: [ContentBlock] = []
    /// The notes and `updated_at` this edit started from; the save only writes
    /// if the server still has this version (Carousel edits the same column).
    @State private var baseNotes: [ContentBlock]?
    @State private var token: String?
    @State private var saving = false
    @State private var conflict: Conflict?
    @State private var saveError: String?
    /// Seeds the editor once: `.task` re-runs whenever the view reappears
    /// (tab switch, a cover closing), and a re-seed would wipe unsaved edits.
    @State private var loadGate = TripNotesLoadGate()
    @State private var confirmLeave = false

    init(trip: Trip) { self.trip = trip }

    /// Unsaved edits: Back asks first, and the swipe back / sheet swipe-down
    /// that would skip the question are off until they're saved or discarded.
    private var isDirty: Bool {
        phase == .ready && TripNotesSync.hasUnsavedChanges(blocks: blocks, base: baseNotes)
    }

    var body: some View {
        content
            .navigationTitle("Trip Notes")
            #if !targetEnvironment(macCatalyst)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            // Hiding the system back button also turns off the edge-swipe pop.
            .navigationBarBackButtonHidden(isDirty)
            .interactiveDismissDisabled(isDirty)
            .toolbar {
                if isDirty {
                    ToolbarItem(placement: .navigation) {
                        Button { confirmLeave = true } label: {
                            Label("Back", systemImage: "chevron.backward")
                        }
                        .disabled(saving)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") { Task { await save() } }.horizonToolbarLabel()
                        .disabled(saving || phase != .ready)
                }
            }
            .confirmationDialog("Save your changes to these notes?", isPresented: $confirmLeave,
                                titleVisibility: .visible) {
                Button("Save") { Task { await save() } }.disabled(saving)
                Button("Discard Changes", role: .destructive) {
                    trips.notesDrafts.clear(trip.id)
                    dismiss()
                }.disabled(saving)
                Button("Keep Editing", role: .cancel) {}
            }
            .task { await loadFresh() }
            // Every edit is also held outside this view (horizon#12): a tab re-tap
            // or the sidebar shell's remount tears the editor down without asking.
            .onChange(of: blocks) { keepDraft() }
            // `presenting:` hands the payload to the buttons: the isPresented
            // setter clears `conflict` BEFORE a button's action runs.
            .alert("Notes changed elsewhere", isPresented: Binding(
                get: { conflict != nil }, set: { if !$0 { conflict = nil } }),
                presenting: conflict
            ) { c in
                Button("Keep Both") { apply(c, keepBoth: true) }
                Button("Use Theirs", role: .destructive) { apply(c, keepBoth: false) }
                Button("Keep Editing", role: .cancel) {}
            } message: { _ in
                Text("These notes were changed in Carousel or on another device since you opened them. Nothing was overwritten and your edits are still here.")
            }
            .alert("Couldn't Save Notes", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } }),
                presenting: saveError
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message + " Your edits are still here.")
            }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            BlockDocumentEditor(blocks: $blocks)
        case .unreadable:
            ContentUnavailableView {
                Label("Notes Can't Be Shown", systemImage: "square.dashed")
            } description: {
                Text(TripNotesSync.unreadableMessage)
            } actions: {
                // Nothing is being edited here, so a reload can't replace her typing.
                Button("Try Again") {
                    loadGate.reopen()
                    Task { await loadFresh() }
                }
            }
        case .loadFailed(let message):
            ContentUnavailableView {
                Label("Couldn't Load Notes", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message + " Nothing will be saved from an older copy.")
            } actions: {
                Button("Try Again") { Task { await loadFresh() } }
            }
        }
    }

    private func loadFresh() async {
        guard let load = loadGate.begin() else { return }
        // Unsaved edits from an editor that was torn down come back with the base
        // and token they were typed against, so a stale draft still meets the
        // save guard and the conflict alert rather than overwriting anything.
        if let draft = trips.notesDrafts.draft(for: trip.id) {
            guard loadGate.finish(load, succeeded: true) == .seed else { return }
            blocks = draft.blocks
            baseNotes = draft.base
            token = draft.token
            phase = .ready
            return
        }
        phase = .loading
        do {
            let copy = try await trips.refreshTripNotes(tripID: trip.id)
            guard loadGate.finish(load, succeeded: true) == .seed else { return }
            blocks = copy.notes ?? []
            baseNotes = copy.notes
            token = copy.token
            phase = copy.unreadable ? .unreadable : .ready
        } catch {
            // Leaving mid-load cancels `.task`: stay unseeded, the next appear loads again.
            let cancelled = TripNotesLoadGate.isCancellation(error)
            if loadGate.finish(load, succeeded: false, cancelled: cancelled) == .showError {
                phase = .loadFailed(error.localizedDescription)
            }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let result = await trips.saveTripNotes(tripID: trip.id, blocks: BlockDocumentEditor.cleaned(blocks),
                                               base: baseNotes, token: token)
        switch result {
        case .saved:
            trips.notesDrafts.clear(trip.id)
            dismiss()
        case let .conflict(theirs, newToken): conflict = Conflict(theirs: theirs, token: newToken)
        case let .failed(message): saveError = message   // her text stays on screen
        }
    }

    /// Rebase onto the server's version. Nothing is written until she saves again.
    private func apply(_ c: Conflict, keepBoth: Bool) {
        let r = TripNotesSync.resolve(theirs: c.theirs, token: c.token, keepBoth: keepBoth,
                                      mine: BlockDocumentEditor.cleaned(blocks))
        blocks = r.blocks
        baseNotes = r.base
        token = r.token
        keepDraft()
    }

    private func keepDraft() {
        guard phase == .ready else { return }
        trips.notesDrafts.update(trip.id, blocks: blocks, base: baseNotes, token: token)
    }
}
