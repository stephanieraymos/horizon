import Foundation

/// What kind of plan a `fam_trips` row represents. Defaults to `.trip`, so the
/// same rich planner (places, people, reservations, countdown) backs parties and
/// gatherings too — with travel-specific labels swapped out for non-trips.
enum PlanKind: String, Codable, CaseIterable, Hashable, Identifiable {
    case trip, party, gathering, dinner, celebration, other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .trip:        return "Trip"
        case .party:       return "Party"
        case .gathering:   return "Gathering"
        case .dinner:      return "Dinner"
        case .celebration: return "Celebration"
        case .other:       return "Event"
        }
    }

    var systemImage: String {
        switch self {
        case .trip:        return "airplane"
        case .party:       return "party.popper.fill"
        case .gathering:   return "person.3.fill"
        case .dinner:      return "fork.knife"
        case .celebration: return "balloon.2.fill"
        case .other:       return "calendar"
        }
    }

    /// True only for actual travel — gates transportation, packing, passports, etc.
    var isTravel: Bool { self == .trip }

    /// Field labels adapt to the kind.
    var locationLabel: String { isTravel ? "Destination" : "Location" }
    var peopleLabel: String   { isTravel ? "Travelers" : "Guests" }
    var placesLabel: String   { isTravel ? "Places" : "Where" }
}

extension PlanKind {
    /// What the "+" on a plan's bookings offers. A party or dinner was being offered
    /// Flight, Lodging, Car, Train and Ferry first; existing bookings of any type
    /// still show, this only shapes what's suggested.
    var bookingTypes: [ReservationType] {
        isTravel ? ReservationType.allCases : [.dining, .event, .activity, .themepark, .other]
    }
}

enum TripStatus: String, Codable, CaseIterable, Hashable {
    case planning
    case booked
    case inProgress = "in_progress"
    case done

    var label: String {
        switch self {
        case .planning:   return "Planning"
        case .booked:     return "Booked"
        case .inProgress: return "In Progress"
        case .done:       return "Done"
        }
    }

    var systemImage: String {
        switch self {
        case .planning:   return "pencil.and.list.clipboard"
        case .booked:     return "checkmark.seal"
        case .inProgress: return "airplane.departure"
        case .done:       return "flag.checkered"
        }
    }
}

/// Mirror of `fam_trips`. A trip with no `departDate` is a "someday" / TBD trip
/// (the bucket-list layer). `status` values stay compatible with TheGlade's
/// decoder — someday-ness is expressed by absent dates, not a new status value.
struct Trip: Codable, Identifiable, Hashable {
    let id: UUID
    var familyID: UUID
    var name: String
    /// trip | party | gathering | … — drives label swaps and which sections show.
    var kind: PlanKind
    var destination: String?
    var destinationID: UUID?
    var departDate: Date?
    var returnDate: Date?
    var travelers: [String]?
    var coverPhotoURL: String?
    var transportation: String?
    var status: TripStatus
    var budget: Double?
    var placeID: UUID?
    /// "Not going" — hidden from the main lists, restorable.
    var archived: Bool
    var createdBy: UUID?
    var createdAt: Date?
    var updatedAt: Date?
    /// `updated_at` exactly as the server sent it — the concurrency token for the
    /// guarded notes save (`.eq("updated_at", …)`). A `Date` round trip can lose
    /// the microseconds, and then the guard never matches. Decode-only.
    var updatedAtToken: String?
    /// Rich-text notes document, SHARED with Carousel. Decode-only here and never
    /// in `encode`; saved only via TripsStore.saveTripNotes (guarded on
    /// `updated_at`) so a plain trip upsert never clobbers it.
    var notesContent: [ContentBlock]?
    /// `notes_content` is present but not decodable (so `notesContent` is nil).
    /// Never treat this as empty notes. Decode-only.
    var notesUnreadable = false
    /// Cover framing focal point (0..1). Center by default.
    var coverFocusX: Double = 0.5
    var coverFocusY: Double = 0.5
    /// Cached weather. Decode-only; saved via TripsStore.saveWeatherCache.
    var weatherCache: WeatherCache?
    /// Multi-day plans: a stay (count nights) or something she goes to each day
    /// and comes home from (count days). nil = the kind's default — trips stay
    /// over, events don't. Aftershock is a "trip" to a festival she drives home
    /// from every night: 4 days, not 3 nights.
    var overnight: Bool?
    /// Optional local start time on `departDate` ("19:00:00"). Decode-only here;
    /// saved via TripsStore.saveStartTime so a plain trip upsert never clears it
    /// (and builds from before 2026-09-14, which don't know it, leave it alone).
    var startTime: String?

    // MARK: Derived

    /// The moment the plan starts: `departDate` at `startTime`, or the start of
    /// that day when no time is set. Nil for a someday plan.
    var startMoment: Date? {
        departDate.map { TimeOfDay.moment(on: $0, time: startTime) }
    }

    var isSomeday: Bool { departDate == nil }

    /// End of the trip for past/upcoming bucketing (return date, else depart).
    private var endReference: Date? { returnDate ?? departDate }

    var isPast: Bool {
        guard let end = endReference else { return false }
        return end < Calendar.current.startOfDay(for: Date())
    }

    var isUpcoming: Bool { !isSomeday && !isPast }

    /// Whole days from today until departure (negative if already departed).
    var daysUntilDeparture: Int? {
        guard let depart = departDate else { return nil }
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: Date()),
                                  to: cal.startOfDay(for: depart)).day
    }

    var nights: Int? {
        guard let a = departDate, let b = returnDate else { return nil }
        return Calendar.current.dateComponents([.day], from: a, to: b).day
    }

    /// Whether a multi-day plan counts nights (a stay) or days (go each day).
    var staysOvernight: Bool { overnight ?? kind.isTravel }

    /// "3 nights" for a stay, "4 days" for a plan she goes to each day and
    /// comes home from; nil for a one-day plan.
    var lengthLabel: String? {
        guard let n = nights, n > 0 else { return nil }
        if staysOvernight { return "\(n) night\(n == 1 ? "" : "s")" }
        return "\(n + 1) days"
    }

    /// Short human countdown for lists and the detail header.
    var countdownText: String {
        if isSomeday { return "Someday" }
        guard let days = daysUntilDeparture else { return "" }
        if let end = returnDate, days <= 0,
           end.isOnOrAfter(Calendar.current.startOfDay(for: Date())) { return "Now" }
        if days < 0 { return departDate.map { Self.yearFormatter.string(from: $0) } ?? "" }
        if days == 0 { return "Today" }
        if days == 1 { return "Tomorrow" }
        if days < 30 { return "in \(days) days" }
        let weeks = days / 7
        if days < 60 { return "in \(weeks) weeks" }
        let months = days / 30
        return "in \(months) months"
    }

    /// Compact countdown for narrow list chips ("6 mo", "3 wk", "12 d"). The
    /// detail header keeps the long `countdownText`.
    var shortCountdownText: String {
        if isSomeday { return "Someday" }
        guard let days = daysUntilDeparture else { return "" }
        if let end = returnDate, days <= 0,
           end.isOnOrAfter(Calendar.current.startOfDay(for: Date())) { return "Now" }
        if days < 0 { return departDate.map { Self.yearFormatter.string(from: $0) } ?? "" }
        if days == 0 { return "Today" }
        if days == 1 { return "Tomorrow" }
        if days >= 60 { return "\(days / 30) mo" }
        if days >= 30 { return "\(days / 7) wk" }
        return "\(days) d"
    }

    static let yearFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy"; return f
    }()

    // MARK: Codable

    enum CodingKeys: String, CodingKey {
        case id
        case familyID = "family_id"
        case name, kind, destination
        case destinationID = "destination_id"
        case departDate = "depart_date"
        case returnDate = "return_date"
        case travelers
        case coverPhotoURL = "cover_photo_url"
        case transportation, status, budget
        case placeID = "place_id"
        case archived, overnight
        case createdBy = "created_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case notesContent = "notes_content"
        case coverFocusX = "cover_focus_x"
        case coverFocusY = "cover_focus_y"
        case weatherCache = "weather_cache"
        case startTime = "start_time"
    }

    init(id: UUID = UUID(), familyID: UUID, name: String, kind: PlanKind = .trip,
         destination: String? = nil,
         destinationID: UUID? = nil, departDate: Date? = nil, returnDate: Date? = nil,
         travelers: [String]? = nil, coverPhotoURL: String? = nil, transportation: String? = nil,
         status: TripStatus = .planning, budget: Double? = nil, placeID: UUID? = nil,
         archived: Bool = false, createdBy: UUID? = nil) {
        self.id = id; self.familyID = familyID; self.name = name; self.kind = kind
        self.destination = destination; self.destinationID = destinationID
        self.departDate = departDate; self.returnDate = returnDate
        self.travelers = travelers; self.coverPhotoURL = coverPhotoURL
        self.transportation = transportation; self.status = status
        self.budget = budget; self.placeID = placeID; self.archived = archived
        self.createdBy = createdBy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id            = try c.decode(UUID.self, forKey: .id)
        familyID      = try c.decode(UUID.self, forKey: .familyID)
        name          = try c.decode(String.self, forKey: .name)
        kind          = (try? c.decode(PlanKind.self, forKey: .kind)) ?? .trip
        destination   = try c.decodeIfPresent(String.self, forKey: .destination)
        destinationID = try c.decodeIfPresent(UUID.self, forKey: .destinationID)
        departDate    = try decodeDateOnlyIfPresent(c, forKey: .departDate)
        returnDate    = try decodeDateOnlyIfPresent(c, forKey: .returnDate)
        travelers     = try c.decodeIfPresent([String].self, forKey: .travelers)
        coverPhotoURL = try c.decodeIfPresent(String.self, forKey: .coverPhotoURL)
        transportation = try c.decodeIfPresent(String.self, forKey: .transportation)
        status        = (try? c.decode(TripStatus.self, forKey: .status)) ?? .planning
        budget        = try c.decodeIfPresent(Double.self, forKey: .budget)
        placeID       = try c.decodeIfPresent(UUID.self, forKey: .placeID)
        archived      = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        overnight     = try c.decodeIfPresent(Bool.self, forKey: .overnight)
        createdBy     = try c.decodeIfPresent(UUID.self, forKey: .createdBy)
        createdAt     = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt     = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        updatedAtToken = try? c.decodeIfPresent(String.self, forKey: .updatedAt)
        // Blocks decode tolerantly; a column that still can't be read must not
        // hide the trip, and must not look empty either: it is flagged, the
        // editor shows it read-only, and saveTripNotes refuses to write over it.
        (notesContent, notesUnreadable) = TripNotesSync.decodeNotes(c, forKey: .notesContent)
        coverFocusX   = try c.decodeIfPresent(Double.self, forKey: .coverFocusX) ?? 0.5
        coverFocusY   = try c.decodeIfPresent(Double.self, forKey: .coverFocusY) ?? 0.5
        weatherCache  = try c.decodeIfPresent(WeatherCache.self, forKey: .weatherCache)
        startTime     = try c.decodeIfPresent(String.self, forKey: .startTime)
    }

    /// Encodes only the writable columns (for upsert). Timestamps and created_by
    /// are left to the database defaults.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(familyID, forKey: .familyID)
        try c.encode(name, forKey: .name)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(destination, forKey: .destination)
        try c.encodeIfPresent(destinationID, forKey: .destinationID)
        if let departDate { try encodeDateOnly(&c, departDate, forKey: .departDate) }
        else { try c.encodeNil(forKey: .departDate) }
        if let returnDate { try encodeDateOnly(&c, returnDate, forKey: .returnDate) }
        else { try c.encodeNil(forKey: .returnDate) }
        // Always written (null = nobody), so clearing every traveller saves (horizon#36).
        if let travelers { try c.encode(travelers, forKey: .travelers) } else { try c.encodeNil(forKey: .travelers) }
        try c.encodeIfPresent(coverPhotoURL, forKey: .coverPhotoURL)
        try c.encodeIfPresent(transportation, forKey: .transportation)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(budget, forKey: .budget)
        try c.encodeIfPresent(placeID, forKey: .placeID)
        try c.encode(archived, forKey: .archived)
        // Always written (null = the kind's default), so switching back clears it.
        try c.encode(overnight, forKey: .overnight)
    }
}

extension TripStatus {
    /// The same four stored values, in words that fit the plan. "Booked", "In
    /// Progress" and a departing airplane read wrong on a dinner or a party.
    func label(for kind: PlanKind) -> String {
        guard !kind.isTravel else { return label }
        switch self {
        case .planning:   return "Planning"
        case .booked:     return "Confirmed"
        case .inProgress: return "Happening"
        case .done:       return "Done"
        }
    }

    func systemImage(for kind: PlanKind) -> String {
        guard !kind.isTravel else { return systemImage }
        switch self {
        case .planning:   return "pencil.and.list.clipboard"
        case .booked:     return "checkmark.seal"
        case .inProgress: return "sparkles"
        case .done:       return "flag.checkered"
        }
    }
}
