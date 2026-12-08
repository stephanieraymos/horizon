import Foundation

/// A dated family milestone with a live day-away countdown — birthdays,
/// anniversaries, vacations, holidays, and one-off events. Shares the
/// `fam_events` table with TheGlade on the same backend; unknown columns
/// (cover_photo_url, album_id) decode harmlessly.
struct FamilyEvent: Codable, Identifiable, Hashable {
    let id: UUID
    let familyID: UUID
    var title: String
    var eventType: String?
    var eventDate: Date
    /// Optional local time ("19:30:00"). Nil = all day — count to midnight.
    /// Written only by `EventsStore.saveTime` and the editor's upsert.
    var eventTime: String?
    var isAnnual: Bool
    var description: String?
    var emoji: String?
    var coverPhotoURL: String?
    /// Photo framing (0..1) on the countdown card. Decode-only — saved via
    /// EventsStore.saveCoverFocus, so no upsert (Horizon's or The Glade's) touches it.
    var coverFocusX: Double = 0.5
    var coverFocusY: Double = 0.5
    var members: [String]?
    var albumID: UUID?
    /// Optional link to a Trip — tapping the countdown opens the trip.
    var tripID: UUID?
    var createdBy: UUID?
    let createdAt: Date
    let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case familyID = "family_id"
        case title
        case eventType = "event_type"
        case eventDate = "event_date"
        case eventTime = "event_time"
        case isAnnual = "is_annual"
        case description, emoji
        case coverPhotoURL = "cover_photo_url"
        case coverFocusX = "cover_focus_x"
        case coverFocusY = "cover_focus_y"
        case members
        case albumID = "album_id"
        case tripID = "trip_id"
        case createdBy = "created_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id            = try c.decode(UUID.self, forKey: .id)
        familyID      = try c.decode(UUID.self, forKey: .familyID)
        title         = try c.decode(String.self, forKey: .title)
        eventType     = try c.decodeIfPresent(String.self, forKey: .eventType)
        eventDate     = try decodeDateOnly(c, forKey: .eventDate)
        eventTime     = try c.decodeIfPresent(String.self, forKey: .eventTime)
        isAnnual      = (try? c.decode(Bool.self, forKey: .isAnnual)) ?? false
        description   = try c.decodeIfPresent(String.self, forKey: .description)
        emoji         = try c.decodeIfPresent(String.self, forKey: .emoji)
        coverPhotoURL = try c.decodeIfPresent(String.self, forKey: .coverPhotoURL)
        coverFocusX   = try c.decodeIfPresent(Double.self, forKey: .coverFocusX) ?? 0.5
        coverFocusY   = try c.decodeIfPresent(Double.self, forKey: .coverFocusY) ?? 0.5
        members       = try c.decodeIfPresent([String].self, forKey: .members)
        albumID       = try c.decodeIfPresent(UUID.self, forKey: .albumID)
        tripID        = try c.decodeIfPresent(UUID.self, forKey: .tripID)
        createdBy     = try c.decodeIfPresent(UUID.self, forKey: .createdBy)
        createdAt     = try c.decode(Date.self, forKey: .createdAt)
        updatedAt     = try c.decode(Date.self, forKey: .updatedAt)
    }

    // MARK: - Memberwise init (for synthesized / in-memory events)

    init(
        id: UUID,
        familyID: UUID,
        title: String,
        eventType: String? = nil,
        eventDate: Date,
        eventTime: String? = nil,
        isAnnual: Bool = false,
        description: String? = nil,
        emoji: String? = nil,
        coverPhotoURL: String? = nil,
        members: [String]? = nil,
        albumID: UUID? = nil,
        tripID: UUID? = nil,
        createdBy: UUID? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id            = id
        self.familyID      = familyID
        self.title         = title
        self.eventType     = eventType
        self.eventDate     = eventDate
        self.eventTime     = eventTime
        self.isAnnual      = isAnnual
        self.description   = description
        self.emoji         = emoji
        self.coverPhotoURL = coverPhotoURL
        self.members       = members
        self.albumID       = albumID
        self.tripID        = tripID
        self.createdBy     = createdBy
        self.createdAt     = createdAt
        self.updatedAt     = updatedAt
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(familyID, forKey: .familyID)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(eventType, forKey: .eventType)
        try encodeDateOnly(&c, eventDate, forKey: .eventDate)
        try c.encodeIfPresent(eventTime, forKey: .eventTime)
        try c.encode(isAnnual, forKey: .isAnnual)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(emoji, forKey: .emoji)
        try c.encodeIfPresent(coverPhotoURL, forKey: .coverPhotoURL)
        try c.encodeIfPresent(members, forKey: .members)
        try c.encodeIfPresent(albumID, forKey: .albumID)
        try c.encodeIfPresent(tripID, forKey: .tripID)
        try c.encodeIfPresent(createdBy, forKey: .createdBy)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    // MARK: - Computed

    /// For annual events: next upcoming occurrence of this month+day.
    /// For one-time events: the event date itself.
    var nextOccurrenceDate: Date {
        guard isAnnual else { return eventDate }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var comps = cal.dateComponents([.month, .day], from: eventDate)
        comps.year = cal.component(.year, from: today)
        if let candidate = cal.date(from: comps), candidate.isOnOrAfter(today) {
            return candidate
        }
        comps.year = (comps.year ?? cal.component(.year, from: today)) + 1
        return cal.date(from: comps) ?? eventDate
    }

    /// The exact moment the countdown lands on: the next occurrence (annual) or
    /// the date, at `eventTime` — or the start of that day when there's no time.
    /// On the day itself this stays today's moment even once it has passed, so
    /// the detail screen can say "it's today" rather than jump a year ahead.
    var nextMoment: Date {
        TimeOfDay.moment(on: isAnnual ? nextOccurrenceDate : eventDate, time: eventTime)
    }

    /// Whole-day distance from today to the event's next display date.
    /// Uses nextOccurrenceDate for annual events so the countdown always
    /// points forward.
    var daysAway: Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let target = cal.startOfDay(for: isAnnual ? nextOccurrenceDate : eventDate)
        return cal.dateComponents([.day], from: today, to: target).day ?? 0
    }

    /// How many years will have elapsed at the next occurrence.
    /// e.g. born Oct 7 1992 → turns 33 in 2025.
    /// Returns nil for non-annual events or when the result would be ≤ 0.
    var yearsAtNextOccurrence: Int? {
        guard isAnnual else { return nil }
        let cal = Calendar.current
        let originYear = cal.component(.year, from: eventDate)
        let nextYear   = cal.component(.year, from: nextOccurrenceDate)
        let years = nextYear - originYear
        return years > 0 ? years : nil
    }
}

// MARK: - Event types

enum FamilyEventType: String, CaseIterable {
    case birthday    = "Birthday"
    case anniversary = "Anniversary"
    case vacation    = "Vacation"
    case holiday     = "Holiday"
    case outing      = "Outing"
    case school      = "School Event"
    case milestone   = "Milestone"
    case other       = "Other"

    /// What the countdown editor offers for a NEW countdown. Vacation, Outing and
    /// School Event are things you attend — plans — so they aren't offered; an
    /// existing row that has one keeps it (see `EventEditView.pickerTypes`).
    static var countdownTypes: [FamilyEventType] {
        [.birthday, .anniversary, .holiday, .milestone, .other]
    }

    /// Types that auto-repeat every year and benefit from start-year tracking.
    static var annualTypes: Set<String> {
        [birthday.rawValue, anniversary.rawValue]
    }
}

extension FamilyEvent {
    /// The row `EventsStore.syncCountdown` writes for a dated plan: a linked
    /// one-off "Vacation". Anything else linked to a plan is a countdown the plan
    /// was made FROM ("Plan a dinner" on the anniversary), which is hers.
    ///
    /// Heuristic: before 2026-09-13 the countdown editor defaulted to Vacation,
    /// so a countdown she saved without changing the type and then planned a
    /// trip around looks the same. None existed when this was written.
    var isPlanCopy: Bool {
        tripID != nil && eventType == FamilyEventType.vacation.rawValue && !isAnnual
    }
}
