import Foundation
import Observation
import Supabase

/// Loads and persists dated family milestones from the shared `fam_events`
/// table. RLS scopes every query to the caller's family. Powers the Countdown
/// tab's day-away board.
@Observable
@MainActor
final class EventsStore {
    private(set) var events: [FamilyEvent] = []
    private(set) var isLoading = false
    var error: String?

    /// Upcoming events, sorted by next display date.
    /// Annual events always appear here (they always have a future occurrence).
    var upcoming: [FamilyEvent] {
        let today = Calendar.current.startOfDay(for: Date())
        return events
            .filter {
                let date = $0.isAnnual ? $0.nextOccurrenceDate : $0.eventDate
                return Calendar.current.startOfDay(for: date).isOnOrAfter(today)
            }
            .sorted {
                let d0 = $0.isAnnual ? $0.nextOccurrenceDate : $0.eventDate
                let d1 = $1.isAnnual ? $1.nextOccurrenceDate : $1.eventDate
                return d0 < d1
            }
    }

    /// Past events — excludes annual events since they always recur.
    var memories: [FamilyEvent] {
        let today = Calendar.current.startOfDay(for: Date())
        return events
            .filter {
                guard !$0.isAnnual else { return false }
                return Calendar.current.startOfDay(for: $0.eventDate) < today
            }
            .sorted { $0.eventDate > $1.eventDate }
    }

    /// True once a load has SUCCEEDED for this account (observed, unlike
    /// `freshness`), so the widget waits for countdowns before publishing.
    private(set) var hasLoaded = false
    /// The last load's failure (nil after a success), for RootView's 42501 recovery.
    @ObservationIgnored private(set) var lastLoadFailure: Error?
    @ObservationIgnored private let flight = LoadFlight("load.events")
    @ObservationIgnored private var freshness = LoadFreshness()

    /// Loads only when the last SUCCESSFUL load is older than `maxAge`.
    func refreshIfStale(maxAge: TimeInterval = 60) async {
        guard !freshness.isFresh(maxAge: maxAge) else { return }
        await load()
    }

    /// Single-flight (horizon#2); publishes only on success, never across an
    /// account change.
    func load(joining: Bool = true) async {
        #if DEBUG
        guard !DemoMode.isActive else { return }
        #endif
        try? await flight.run(joining: joining) { [weak self] in
            await self?.performLoad()
        }
    }

    private func performLoad() async {
        let epoch = LoadEpoch.current
        isLoading = true
        defer { isLoading = false }
        do {
            let rows: [FamilyEvent] = try await supabase
                .from("fam_events")
                .select()
                .order("event_date", ascending: true)
                .limit(TripsStore.rowLimit)
                .execute()
                .value
            guard LoadFlight.isCurrent(epoch) else { return }
            events = rows
            error = nil
            lastLoadFailure = nil
            hasLoaded = true
            freshness.markLoaded()
        } catch {
            guard LoadFlight.isCurrent(epoch), !ActionErrors.isCancellation(error) else { return }
            self.error = error.localizedDescription
            lastLoadFailure = error
        }
    }

    /// Sign-out or a different account: nothing of the old account survives.
    func resetForAccountChange() {
        flight.cancel()
        freshness.reset()
        events = []
        isLoading = false
        error = nil
        lastLoadFailure = nil
        hasLoaded = false
    }

    @discardableResult
    func upsert(
        id: UUID?,
        familyID: UUID,
        title: String,
        eventType: String?,
        eventDate: Date,
        // No default on purpose: event_time is always written, so a caller that
        // forgot it would silently clear the countdown's time.
        eventTime: String?,
        isAnnual: Bool,
        description: String?,
        emoji: String?,
        members: [String]?,
        tripID: UUID? = nil,
        createdBy: UUID?
    ) async -> Bool {
        struct EventUpsert: Encodable {
            let id: UUID?
            let family_id: UUID
            let title: String
            let event_type: String?
            let event_date: String
            let event_time: String?
            let is_annual: Bool
            let description: String?
            let emoji: String?
            let members: [String]?
            let trip_id: UUID?
            let created_by: UUID?

            // Synthesized Encodable drops nil optionals, and PostgREST leaves an
            // omitted column untouched — so clearing the note, the emoji, the
            // people or the time in the editor never cleared anything. Every
            // editable column is always written (null clears it); only id and
            // created_by keep omit-when-nil, so the database fills them.
            enum CodingKeys: String, CodingKey {
                case id, family_id, title, event_type, event_date, event_time, is_annual
                case description, emoji, members, trip_id, created_by
            }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encodeIfPresent(id, forKey: .id)
                try c.encode(family_id, forKey: .family_id)
                try c.encode(title, forKey: .title)
                try c.encodeIfPresent(event_type, forKey: .event_type)
                try c.encode(event_date, forKey: .event_date)
                try c.encode(event_time, forKey: .event_time)
                try c.encode(is_annual, forKey: .is_annual)
                try c.encode(description, forKey: .description)
                try c.encode(emoji, forKey: .emoji)
                try c.encode(members, forKey: .members)
                try c.encodeIfPresent(trip_id, forKey: .trip_id)
                try c.encodeIfPresent(created_by, forKey: .created_by)
            }
        }

        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone.current

        let payload = EventUpsert(
            id: id,
            family_id: familyID,
            title: title,
            event_type: eventType?.nilIfBlank,
            event_date: f.string(from: eventDate),
            event_time: eventTime?.nilIfBlank,
            is_annual: isAnnual,
            description: description?.nilIfBlank,
            emoji: emoji?.nilIfBlank,
            members: members?.isEmpty == false ? members : nil,
            trip_id: tripID,
            created_by: createdBy
        )

        do {
            let saved: FamilyEvent = try await supabase
                .from("fam_events")
                .upsert(payload, onConflict: "id")
                .select()
                .single()
                .execute()
                .value
            flight.noteWrite()
            if let idx = events.firstIndex(where: { $0.id == saved.id }) {
                events[idx] = saved
            } else {
                events.append(saved)
            }
            return true
        } catch {
            self.error = error.localizedDescription
            ActionErrors.shared.report("save the countdown", error)
            return false
        }
    }

    /// Sets or clears a countdown's exact time without touching anything else
    /// on the row. `time` is "HH:mm:ss"; nil writes an explicit JSON null (a
    /// nil optional in a synthesized Encodable is dropped, which changes nothing).
    @discardableResult
    func saveTime(eventID: UUID, time: String?) async -> Bool {
        struct P: Encodable {
            let event_time: String?
            func encode(to encoder: Encoder) throws {
                var c = encoder.singleValueContainer()
                try c.encode(["event_time": event_time])
            }
        }
        return await patch(eventID: eventID, P(event_time: time?.nilIfBlank)) { $0.eventTime = time?.nilIfBlank }
    }

    /// Sets or clears a countdown's note (`fam_events.description`, the same
    /// field the editor has always called Description), nothing else.
    @discardableResult
    func saveNote(eventID: UUID, note: String?) async -> Bool {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        struct P: Encodable {
            let description: String?
            func encode(to encoder: Encoder) throws {
                var c = encoder.singleValueContainer()
                try c.encode(["description": description])
            }
        }
        return await patch(eventID: eventID, P(description: trimmed)) { $0.description = trimmed }
    }

    /// Uploads a photo for a countdown's card and points the row at it. A fresh
    /// filename per upload changes the path, so no cache keeps the old photo.
    @discardableResult
    func setCover(eventID: UUID, familyID: UUID, imageData: Data) async -> Bool {
        let path = "\(familyID.uuidString.lowercased())/covers/event-\(eventID.uuidString.lowercased())-\(UUID().uuidString.lowercased()).jpg"
        do {
            try await StorageService.upload(path: path, data: imageData, contentType: "image/jpeg")
        } catch {
            self.error = error.localizedDescription
            return false
        }
        return await saveCover(eventID: eventID, path: path)
    }

    /// Points the row at `path`, or clears it (explicit null) when nil. The
    /// storage object is left in place.
    @discardableResult
    func saveCover(eventID: UUID, path: String?) async -> Bool {
        // A new (or no) photo starts centred — the old framing belonged to the old photo.
        struct P: Encodable {
            let cover_photo_url: String?
            enum CodingKeys: String, CodingKey { case cover_photo_url, cover_focus_x, cover_focus_y }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(cover_photo_url, forKey: .cover_photo_url)   // nil → explicit null
                try c.encode(0.5, forKey: .cover_focus_x)
                try c.encode(0.5, forKey: .cover_focus_y)
            }
        }
        return await patch(eventID: eventID, P(cover_photo_url: path)) {
            $0.coverPhotoURL = path; $0.coverFocusX = 0.5; $0.coverFocusY = 0.5
        }
    }

    /// Saves the photo's framing (focal point 0..1), nothing else.
    @discardableResult
    func saveCoverFocus(eventID: UUID, x: Double, y: Double) async -> Bool {
        struct P: Encodable { let cover_focus_x: Double; let cover_focus_y: Double }
        return await patch(eventID: eventID, P(cover_focus_x: x, cover_focus_y: y)) {
            $0.coverFocusX = x; $0.coverFocusY = y
        }
    }

    private func patch<P: Encodable>(eventID: UUID, _ body: P,
                                     apply: (inout FamilyEvent) -> Void) async -> Bool {
        #if DEBUG
        if DemoMode.isActive {
            if let i = events.firstIndex(where: { $0.id == eventID }) { apply(&events[i]) }
            return true
        }
        #endif
        do {
            // RLS lets only family admins write fam_events, and a filtered-out
            // UPDATE is a silent 204 — so ask for the row back and treat "no row"
            // as a refusal instead of a save that vanishes on the next reload.
            let rows: [PatchedRow] = try await supabase.from("fam_events").update(body)
                .eq("id", value: eventID).select("id").execute().value
            guard !rows.isEmpty else {
                self.error = "Only a family admin can change this countdown."
                return false
            }
            flight.noteWrite()
            if let i = events.firstIndex(where: { $0.id == eventID }) { apply(&events[i]) }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func delete(_ event: FamilyEvent) async -> Bool {
        do {
            let rows: [PatchedRow] = try await supabase
                .from("fam_events")
                .delete()
                .eq("id", value: event.id)
                .select("id")
                .execute()
                .value
            guard !rows.isEmpty else {
                self.error = "Only a family admin can delete this countdown."
                ActionErrors.shared.report("Couldn't delete the countdown. Only a family admin can delete it.")
                return false
            }
            flight.noteWrite()
            events.removeAll { $0.id == event.id }
            return true
        } catch {
            self.error = error.localizedDescription
            ActionErrors.shared.report("delete the countdown", error)
            return false
        }
    }

    #if DEBUG
    /// Demo mode only (`DemoMode`): replace the rows without a fetch.
    func replaceForDemo(_ rows: [FamilyEvent]) { events = rows; hasLoaded = true }
    #endif

    // MARK: - Trip linking

    /// The (loaded) countdown linked to a trip, if any.
    func event(forTrip tripID: UUID) -> FamilyEvent? {
        events.first { $0.tripID == tripID }
    }

    /// Sets or clears the trip link on an existing countdown.
    func linkTrip(_ event: FamilyEvent, tripID: UUID?) async {
        do {
            try await supabase.from("fam_events")
                .update(TripLinkPatch(trip_id: tripID)).eq("id", value: event.id).execute()
            flight.noteWrite()
            if let i = events.firstIndex(where: { $0.id == event.id }) { events[i].tripID = tripID }
        } catch {
            self.error = error.localizedDescription
            ActionErrors.shared.report("link the countdown", error)
        }
    }

    /// Ensures a dated trip has a linked countdown, creating it or keeping its
    /// title/date in sync. Someday trips (no depart date) are skipped. Returns
    /// the linked event's id if one exists/was created.
    @discardableResult
    func syncCountdown(forTripID tripID: UUID, familyID: UUID, name: String,
                       departDate: Date?, startTime: String?, createdBy: UUID?) async -> UUID? {
        guard let departDate else { return nil }

        // Every row linked to the plan (query in case events aren't loaded).
        var linked = events.filter { $0.tripID == tripID }
        if linked.isEmpty {
            do {
                linked = try await supabase.from("fam_events")
                    .select().eq("trip_id", value: tripID).limit(10).execute().value
            } catch {
                // A failed read is not "no countdown yet": writing on it would
                // make a second copy.
                ActionErrors.shared.report("update the countdown", error)
                return nil
            }
        }
        let copy = linked.first(where: \.isPlanCopy)

        // A countdown the plan was made FROM ("Plan a dinner" on the anniversary)
        // is hers and is never touched here — rewriting it turned an annual
        // anniversary into a one-off "Vacation ✈️" named after the dinner. While
        // it sits on the plan's day it already marks that day (Solstice's
        // calendar reads these rows), so no copy is written; once the plan moves
        // off it, the plan gets a copy of its own.
        let cal = Calendar.current
        let marked = linked.first { e in
            !e.isPlanCopy && cal.isDate(e.isAnnual ? e.nextOccurrenceDate : e.eventDate,
                                        inSameDayAs: departDate)
        }
        if let marked {
            // Back on the countdown's day: a copy here would put the day on
            // Solstice's calendar twice, so the copy from when it moved away goes.
            if let copy { await delete(copy) }
            return marked.id
        }

        await upsert(
            id: copy?.id,
            familyID: familyID,
            title: name,
            eventType: FamilyEventType.vacation.rawValue,
            eventDate: departDate,
            // The plan's start time rides along, so Solstice's calendar (which
            // reads these copies) shows a 7 PM dinner at 7 PM, not all day.
            eventTime: startTime,
            isAnnual: false,
            description: copy?.description,
            emoji: copy?.emoji ?? "✈️",
            members: copy?.members,
            tripID: tripID,
            createdBy: copy?.createdBy ?? createdBy)
        return events.first { $0.tripID == tripID && $0.isPlanCopy }?.id ?? copy?.id
    }

    /// Removes the plan's own countdown copy and — unless `keepingLinks` — UNLINKS
    /// any countdown the plan was made from, which is hers and outlives the plan.
    /// This deleted every linked row, so marking the anniversary dinner "Not
    /// going" deleted the anniversary.
    ///
    /// "Not going" keeps the link (`keepingLinks: true`): an archived plan isn't
    /// listed, so the countdown shows on its own anyway, and Restore finds it
    /// still linked instead of writing a second row for the same day.
    /// After the plan itself was deleted: the `fam_trips_drop_plan_copy` trigger
    /// (migration 20261209190000) already removed the copy and unlinked the rest in
    /// the same transaction, so only local state changes. A second request could
    /// fail and orphan the copy, which is why it moved to the database.
    func forgetDeletedTrip(_ tripID: UUID) {
        flight.noteWrite()
        events.removeAll { $0.tripID == tripID && $0.isPlanCopy }
        for i in events.indices where events[i].tripID == tripID { events[i].tripID = nil }
    }

    func deleteForTrip(_ tripID: UUID, keepingLinks: Bool = false) async {
        do {
            try await supabase.from("fam_events").delete()
                .eq("trip_id", value: tripID)
                .eq("event_type", value: FamilyEventType.vacation.rawValue)
                .eq("is_annual", value: false)
                .execute()
            flight.noteWrite()
            events.removeAll { $0.tripID == tripID && $0.isPlanCopy }
            guard !keepingLinks else { return }
            try await supabase.from("fam_events")
                .update(TripLinkPatch(trip_id: nil))
                .eq("trip_id", value: tripID)
                .execute()
            flight.noteWrite()
            for i in events.indices where events[i].tripID == tripID { events[i].tripID = nil }
        } catch {
            self.error = error.localizedDescription
            ActionErrors.shared.report("update the plan's countdown", error)
        }
    }
}

/// `{"trip_id": …}` — with an explicit null when unlinking. A synthesized
/// Encodable skips a nil optional entirely, so the old `P(trip_id: nil)` sent an
/// empty update and "Unlink" never unlinked anything.
private struct TripLinkPatch: Encodable {
    let trip_id: UUID?
    enum CodingKeys: String, CodingKey { case trip_id }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(trip_id, forKey: .trip_id)
    }
}

/// The id a `.select("id")` returns after a single-column patch — empty means
/// RLS filtered the row out and nothing was written.
private struct PatchedRow: Decodable { let id: UUID }
