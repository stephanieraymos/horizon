import Foundation

/// One card on the Itinerary tab: a single booking, or sibling bookings drawn together.
/// Grouping is ON SCREEN ONLY: the stored reservations are never merged or edited.
struct BookingGroup: Identifiable, Equatable {
    let items: [Reservation]
    var id: UUID { items[0].id }
    var first: Reservation { items[0] }
    var type: ReservationType { items[0].type }
    /// Two or more bookings sharing type, place and times (Tent E and Tent F).
    var isSiblings: Bool { items.count > 1 }

    /// "2 bookings, one stay" for lodging, "2 bookings, same time" otherwise.
    var siblingsTitle: String {
        type == .lodging ? "\(items.count) bookings, one stay" : "\(items.count) bookings, same time"
    }
}

/// Pure rules for the booking cards (no views, no store): ordering, grouping and the key facts.
enum BookingGrouping {
    /// Lower-cased, whitespace-collapsed address; nil when blank.
    static func normalizedAddress(_ address: String?) -> String? {
        guard let address else { return nil }
        let parts = address.lowercased().split(whereSeparator: { $0.isWhitespace })
        let joined = parts.joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }

    /// Siblings = same type, same start AND end (a start is required, so undated bookings never
    /// merge) and the same place: the same linked place, or the same address when there is none.
    static func areSiblings(_ a: Reservation, _ b: Reservation) -> Bool {
        guard a.type == b.type, let startA = a.startAt, let startB = b.startAt,
              startA == startB, a.endAt == b.endAt else { return false }
        if let pa = a.placeID, let pb = b.placeID, pa == pb { return true }
        if let addrA = normalizedAddress(a.address), let addrB = normalizedAddress(b.address) {
            return addrA == addrB
        }
        return false
    }

    /// Chronological: by start (undated last), then the stored `sort`, then type, then title.
    /// Compares `timeIntervalSinceReferenceDate`, never `Date` with `>=`/`<=`.
    static func ordered(_ reservations: [Reservation]) -> [Reservation] {
        let typeOrder = Dictionary(uniqueKeysWithValues: ReservationType.allCases.enumerated().map { ($1, $0) })
        return reservations.sorted { a, b in
            switch (a.startAt, b.startAt) {
            case let (x?, y?):
                let tx = x.timeIntervalSinceReferenceDate, ty = y.timeIntervalSinceReferenceDate
                if tx != ty { return tx < ty }
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): break
            }
            if a.sort != b.sort { return a.sort < b.sort }
            let ta = typeOrder[a.type] ?? 0, tb = typeOrder[b.type] ?? 0
            if ta != tb { return ta < tb }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
    }

    /// Ordered cards: each booking joins the first earlier group it is a sibling of.
    static func groups(_ reservations: [Reservation]) -> [BookingGroup] {
        var buckets: [[Reservation]] = []
        for res in ordered(reservations) {
            if let i = buckets.firstIndex(where: { areSiblings($0[0], res) }) {
                buckets[i].append(res)
            } else {
                buckets.append([res])
            }
        }
        return buckets.map { BookingGroup(items: $0) }
    }
}

/// The facts a card shows, with a field left nil when it is missing (so no empty line is drawn).
struct BookingFacts: Equatable {
    var title: String
    var when: String?
    var confirmation: String?
    var address: String?
    var cost: String?
    /// First non-blank line of the notes.
    var notesLine: String?
    var screenshotCount: Int

    static func make(_ r: Reservation, screenshotCount: Int = 0,
                     calendar: Calendar = .current, locale: Locale = .current) -> BookingFacts {
        BookingFacts(
            title: r.title.nilIfBlank ?? r.type.label,
            when: whenText(start: r.startAt, end: r.endAt, calendar: calendar, locale: locale),
            confirmation: r.confirmationNumber?.nilIfBlank,
            address: r.address?.nilIfBlank,
            cost: TripFormat.money(r.costDollars),
            notesLine: firstLine(of: r.notes),
            screenshotCount: screenshotCount)
    }

    static func firstLine(of notes: String?) -> String? {
        guard let notes else { return nil }
        for line in notes.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { return t }
        }
        return nil
    }

    /// "Jul 14, 3:00 PM → Jul 17, 11:00 AM"; the end drops its date when it is the same day.
    static func whenText(start: Date?, end: Date?, calendar: Calendar = .current,
                         locale: Locale = .current) -> String? {
        guard let start else { return nil }
        let s = BookingTime.text(start, calendar: calendar, locale: locale)
        guard let end else { return s }
        guard calendar.isDate(start, inSameDayAs: end) else {
            return "\(s) → \(BookingTime.text(end, calendar: calendar, locale: locale))"
        }
        guard BookingTime.hasTime(end, calendar: calendar) else { return s }
        let timeOnly = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .hour().minute()
        return "\(s) → \(end.formatted(timeOnly))"
    }

    /// The F2 phrase for the booking's start ("Today", "in 3 days", "Day 2 of 4"); nil when undated.
    static func relativeText(start: Date?, end: Date?, today: Date = Date(),
                             calendar: Calendar = .current) -> String? {
        guard let start else { return nil }
        let result = CountdownWording.describe(
            today: CountdownWording.ordinal(of: today, calendar: calendar),
            start: CountdownWording.ordinal(of: start, calendar: calendar),
            end: end.map { CountdownWording.ordinal(of: $0, calendar: calendar) })
        return result.text
    }

    /// Where "Directions" goes: the stored Maps link, else a Maps search for the address.
    static func directionsURL(for r: Reservation) -> URL? {
        if let link = r.mapsURL?.nilIfBlank, let url = URL(string: link) { return url }
        guard let address = r.address?.nilIfBlank,
              let q = address.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        return URL(string: "https://maps.apple.com/?q=\(q)")
    }
}
