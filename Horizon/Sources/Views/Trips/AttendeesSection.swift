import SwiftUI
import Observation
import Supabase

/// Loads + mutates a plan's guest list with RSVP status (fam_trip_attendees).
@Observable
@MainActor
final class AttendeesStore {
    var attendees: [TripAttendee] = []

    /// nil on failure, never []: an empty answer seeds the guest list, so a failed
    /// read taken as empty would re-add removed or existing guests (horizon#2).
    private func fetch(_ tripID: UUID) async -> [TripAttendee]? {
        try? await supabase.from("fam_trip_attendees")
            .select().eq("trip_id", value: tripID).order("created_at").limit(500).execute().value
    }

    /// Load the guest list, seeding it from the plan's existing people (the
    /// `travelers` picked in the editor — stored as names) that don't yet have a
    /// guest row, so converting a trip → party carries those people over as invited
    /// guests. Each seed is (memberID, name): a roster member seeds by id, an ad-hoc
    /// typed-in traveler seeds by name.
    func load(tripID: UUID, familyID: UUID, seeds: [(memberID: UUID?, name: String)] = []) async {
        // A failed read keeps what is shown and seeds nothing.
        guard var rows = await fetch(tripID) else { return }
        // Seed from the plan's travelers ONLY on the first load (empty list) — a
        // one-time trip→party carry-over. Re-seeding on every visit would
        // resurrect guests the user deliberately removed (travelers persist on
        // the trip), making removal of a traveler-guest impossible.
        if rows.isEmpty, !seeds.isEmpty {
            var seededMembers = Set<UUID>()
            var seededNames = Set<String>()
            for s in seeds {
                let key = s.name.lowercased()
                if let mid = s.memberID {
                    // Skip if this person was already seeded by id OR by name
                    // (an ad-hoc traveler with the same name), so no dup rows.
                    if seededMembers.contains(mid) || seededNames.contains(key) { continue }
                } else if seededNames.contains(key) {
                    continue
                }
                _ = await add(tripID: tripID, familyID: familyID,
                              memberID: s.memberID, name: s.memberID == nil ? s.name : nil,
                              reportFailure: false)
                if let mid = s.memberID { seededMembers.insert(mid) }
                seededNames.insert(key)
            }
            guard let seeded = await fetch(tripID) else { return }
            rows = seeded
        }
        attendees = rows
    }

    @discardableResult
    func add(tripID: UUID, familyID: UUID, memberID: UUID?, name: String?,
             reportFailure: Bool = true) async -> Bool {
        struct Row: Encodable {
            let trip_id: String; let family_id: String; let member_id: String?
            let name: String?; let status: String
        }
        do {
            let saved: TripAttendee = try await supabase.from("fam_trip_attendees")
                .insert(Row(trip_id: tripID.uuidString, family_id: familyID.uuidString,
                            member_id: memberID?.uuidString, name: name, status: "invited"))
                .select().single().execute().value
            attendees.append(saved)
            return true
        } catch {
            // The background traveler seed stays quiet; a guest she added is reported.
            if reportFailure { ActionErrors.shared.report("add the guest", error) }
            return false
        }
    }

    private struct IDRow: Decodable { let id: UUID }

    /// Both ask for the row back: a write RLS filters out answers with success and
    /// zero rows (horizon#2).
    func setStatus(_ a: TripAttendee, _ status: RSVPStatus) async {
        struct P: Encodable { let status: String }
        do {
            let rows: [IDRow] = try await supabase.from("fam_trip_attendees")
                .update(P(status: status.rawValue))
                .eq("id", value: a.id).select("id").execute().value
            guard !rows.isEmpty else {
                ActionErrors.shared.report("Couldn't update the RSVP. You may not have permission to change it.")
                return
            }
            if let i = attendees.firstIndex(where: { $0.id == a.id }) { attendees[i].status = status }
        } catch { ActionErrors.shared.report("update the RSVP", error) }
    }

    func remove(_ a: TripAttendee) async {
        do {
            let rows: [IDRow] = try await supabase.from("fam_trip_attendees").delete()
                .eq("id", value: a.id).select("id").execute().value
            guard !rows.isEmpty else {
                ActionErrors.shared.report("Couldn't remove the guest. You may not have permission to remove them.")
                return
            }
            attendees.removeAll { $0.id == a.id }
        } catch { ActionErrors.shared.report("remove the guest", error) }
    }
}

/// Guest list with invited → going/maybe/declined RSVP, for a plan detail page.
struct AttendeesSection: View {
    let tripID: UUID
    let familyID: UUID
    let peopleLabel: String
    /// The plan's existing people (trip travelers, stored as names) to seed the
    /// guest list from.
    var travelerNames: [String] = []

    @Environment(FamilyStore.self) private var family
    @State private var store = AttendeesStore()
    @State private var showAdd = false

    private func displayName(_ a: TripAttendee) -> String {
        if let mid = a.memberID, let n = family.memberName(id: mid) { return n }
        return a.name ?? "Guest"
    }
    private func avatarURL(_ a: TripAttendee) -> String? {
        a.memberID.flatMap { mid in family.members.first { $0.id == mid }?.avatarURL }
    }
    /// The status is always spelled out (icon + text); colour only separates "answered yes/maybe"
    /// (people kind) from "no answer / no" (secondary).
    private func rsvpColor(_ s: RSVPStatus) -> Color {
        switch s {
        case .going, .maybe: DataKind.people.color
        case .invited, .declined: Color.secondary
        }
    }
    private var summary: String {
        let going = store.attendees.filter { $0.status == .going }.count
        let invited = store.attendees.count
        return "\(going) going · \(invited) invited"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(kind: .people, title: peopleLabel,
                          meta: store.attendees.isEmpty ? nil : summary,
                          add: { showAdd = true })

            if store.attendees.isEmpty {
                Text("No \(peopleLabel.lowercased()) yet — tap + to invite.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(store.attendees) { a in
                    HStack(spacing: 10) {
                        PersonAvatar(name: displayName(a), avatarURL: avatarURL(a), size: 32)
                        Text(displayName(a))
                        Spacer()
                        Menu {
                            ForEach(RSVPStatus.allCases, id: \.self) { s in
                                Button { Task { await store.setStatus(a, s) } } label: {
                                    Label(s.label, systemImage: s.systemImage)
                                }
                            }
                            Divider()
                            Button("Remove", systemImage: "trash", role: .destructive) {
                                Task { await store.remove(a) }
                            }
                        } label: {
                            Label(a.status.label, systemImage: a.status.systemImage)
                                .font(.caption.weight(.medium)).foregroundStyle(rsvpColor(a.status))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
        .task {
            await family.refreshIfStale()
            // Resolve each traveler name to a shared `people` row, creating one for
            // ad-hoc names that aren't on the roster yet — so a trip→party's guests
            // all live in `people` (and appear in Glade), never as name-only rows.
            // Only when the roster actually loaded: after a failed load every
            // name looks unmatched, and creating them would duplicate people who
            // already exist. Without a roster, seed nothing this time: seeding
            // runs only while the guest list is empty, so the next visit (with a
            // roster) still seeds, by id. Silent (`reportFailure: false`): nobody
            // tapped anything here.
            let canCreate = family.rosterLoaded
            var seeds: [(memberID: UUID?, name: String)] = []
            for name in (canCreate ? travelerNames : []) {
                if let existing = family.members.first(where: { $0.name == name }) {
                    seeds.append((existing.id, name))
                } else if let created = await family.createMember(name: name, reportFailure: false) {
                    seeds.append((created.id, name))
                } else {
                    seeds.append((nil, name))
                }
            }
            await store.load(tripID: tripID, familyID: familyID, seeds: seeds)
        }
        .foldSafeSheet(isPresented: $showAdd) {
            AddAttendeeSheet(tripID: tripID, familyID: familyID, store: store,
                             existingMemberIDs: Set(store.attendees.compactMap { $0.memberID }))
        }
    }
}

private struct AddAttendeeSheet: View {
    let tripID: UUID
    let familyID: UUID
    let store: AttendeesStore
    let existingMemberIDs: Set<UUID>

    @Environment(FamilyStore.self) private var family
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var query = ""

    /// People not already invited, filtered by the search field.
    private var candidates: [FamilyMember] {
        let available = family.members.filter { !existingMemberIDs.contains($0.id) }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return available }
        return available.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    /// Lowercased display names already on the guest list (roster members by
    /// resolved name + ad-hoc typed names), so the "invite as new" fallback never
    /// offers to add someone who's already invited (a duplicate row).
    private var invitedNames: Set<String> {
        Set(store.attendees.map { a -> String in
            let name = a.memberID.flatMap { mid in family.members.first { $0.id == mid }?.name } ?? a.name ?? ""
            return name.trimmingCharacters(in: .whitespaces).lowercased()
        })
    }

    private func addNew(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        Task {
            // Back every new guest with a real shared `people` row (via
            // FamilyStore → fam_family_members view → people) so they show up in
            // Glade — never store a name-only attendee. Fall back to name-only
            // only if the people insert fails, so the guest isn't lost.
            let member = await family.createMember(name: n, reportFailure: false)
            // Stay open on failure (add reports it through ActionErrors).
            if await store.add(tripID: tripID, familyID: familyID,
                               memberID: member?.id, name: member == nil ? n : nil) { dismiss() }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                // Manual add hides while searching (the search results drive the
                // "invite as new" path instead).
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section("Add someone new") {
                        HStack {
                            TextField("Name", text: $newName)
                            Button("Add") { addNew(newName) }
                                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
                Section("From people") {
                    ForEach(candidates) { m in
                        Button {
                            Task { if await store.add(tripID: tripID, familyID: familyID, memberID: m.id, name: m.name) { dismiss() } }
                        } label: {
                            HStack {
                                Text(m.name).foregroundStyle(.primary)
                                Spacer()
                                Text(m.bucketLabel).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    // No match → offer to invite the typed name as a new guest,
                    // unless that name is already on the guest list (avoid a dup).
                    if candidates.isEmpty {
                        let q = query.trimmingCharacters(in: .whitespaces)
                        if q.isEmpty {
                            Text("No people yet.").foregroundStyle(.secondary)
                        } else if invitedNames.contains(q.lowercased()) {
                            Label("“\(q)” is already invited", systemImage: "checkmark.circle")
                                .foregroundStyle(.secondary)
                        } else {
                            Button {
                                addNew(q)
                            } label: {
                                Label("Invite “\(q)” as a new guest", systemImage: "person.badge.plus")
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search people")
            .navigationTitle("Add Guest")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel() } }
        }
    }
}
