import Foundation

/// One booking the `parse-reservation` edge function read out of pasted text
/// (horizon#17). Every field the text did not state is nil and stays nil: a draft
/// is never completed with a guess, and there is no price field at all.
/// Decoding is tolerant: a malformed field becomes nil rather than failing the list.
struct ReservationDraft: Decodable, Hashable {
    var type: ReservationType
    var title: String?
    var confirmationNumber: String?
    /// "yyyy-MM-dd" and "HH:mm", local wall clock, as written in the text.
    var startDate: String?
    var startTime: String?
    var endDate: String?
    var endTime: String?
    var address: String?
    var details: [String: String]

    private enum CodingKeys: String, CodingKey {
        case type, title, address, details
        case confirmationNumber = "confirmation_number"
        case startDate = "start_date", startTime = "start_time"
        case endDate = "end_date", endTime = "end_time"
    }

    init(type: ReservationType, title: String? = nil, confirmationNumber: String? = nil,
         startDate: String? = nil, startTime: String? = nil, endDate: String? = nil,
         endTime: String? = nil, address: String? = nil, details: [String: String] = [:]) {
        self.type = type; self.title = title; self.confirmationNumber = confirmationNumber
        self.startDate = startDate; self.startTime = startTime
        self.endDate = endDate; self.endTime = endTime
        self.address = address; self.details = details
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            ((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil)?.nilIfBlank
        }
        type = text(.type).flatMap(ReservationType.init(rawValue:)) ?? .other
        title = text(.title)
        confirmationNumber = text(.confirmationNumber)
        startDate = text(.startDate)
        startTime = text(.startTime)
        endDate = text(.endDate)
        endTime = text(.endTime)
        address = text(.address)
        let raw = (try? c.decodeIfPresent([String: String?].self, forKey: .details)) ?? nil
        details = (raw ?? [:]).compactMapValues { $0?.nilIfBlank }
    }

    /// Local date + optional time. A time with no date stays nil: no day is assumed.
    static func moment(date: String?, time: String?, calendar: Calendar = .current) -> Date? {
        guard let date, let day = dateOnly(from: date) else { return nil }
        guard let time else { return day }
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return day }
        // Built from components, never `bySetting:` (which searches forward).
        var comps = calendar.dateComponents([.year, .month, .day], from: day)
        comps.hour = parts[0]
        comps.minute = parts[1]
        return calendar.date(from: comps) ?? day
    }

    /// The unsaved `Reservation` this draft would become. Only fields the text
    /// stated are set; `costCents` is never set from a draft, and detail keys
    /// outside the type's own fields are dropped.
    func reservation(familyID: UUID, tripID: UUID, sort: Int = 0) -> Reservation {
        var r = Reservation(familyID: familyID, tripID: tripID, type: type)
        r.title = title ?? ""
        r.confirmationNumber = confirmationNumber
        r.startAt = Self.moment(date: startDate, time: startTime)
        r.endAt = Self.moment(date: endDate, time: endTime)
        r.address = address
        let allowed = Set(type.detailFields.map(\.key))
        r.details = details.filter { allowed.contains($0.key) }
        r.sort = sort
        return r
    }
}

/// The review list for AI drafts: nothing is confirmed until she ticks it, and
/// only confirmed items are ever handed to the save path.
struct ReservationDraftReview {
    struct Item: Identifiable {
        var reservation: Reservation
        var isConfirmed = false
        var id: UUID { reservation.id }
    }

    var items: [Item]

    init(drafts: [ReservationDraft], familyID: UUID, tripID: UUID) {
        items = drafts.enumerated().map { i, d in
            Item(reservation: d.reservation(familyID: familyID, tripID: tripID, sort: i))
        }
    }

    init(items: [Item] = []) { self.items = items }

    var confirmedReservations: [Reservation] { items.filter(\.isConfirmed).map(\.reservation) }
    var confirmedCount: Int { items.filter(\.isConfirmed).count }

    /// After a save: the confirmed items that saved leave the list; the ones that
    /// failed stay confirmed for a retry, and unconfirmed ones stay as they were.
    mutating func removeSaved(failed: [Reservation]) {
        let failedIDs = Set(failed.map(\.id))
        items.removeAll { $0.isConfirmed && !failedIDs.contains($0.id) }
    }
}
