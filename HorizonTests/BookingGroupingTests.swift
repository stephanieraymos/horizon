import XCTest
@testable import Horizon

/// T2: the booking card rules (grouping, ordering, key facts). Grouping is on screen only.
final class BookingGroupingTests: XCTestCase {
    private let family = UUID(), trip = UUID()
    private let cal = Calendar(identifier: .gregorian)

    private func day(_ d: Int, _ h: Int = 15) -> Date {
        cal.date(from: DateComponents(year: 2027, month: 7, day: d, hour: h))!
    }

    private func booking(_ title: String, type: ReservationType = .lodging, start: Date? = nil,
                         end: Date? = nil, address: String? = nil, place: UUID? = nil,
                         sort: Int = 0) -> Reservation {
        Reservation(familyID: family, tripID: trip, type: type, title: title, startAt: start,
                    endAt: end, address: address, placeID: place, sort: sort)
    }

    func testSameTypePlaceAndTimesGroup() {
        let place = UUID()
        let e = booking("Tent E", start: day(14), end: day(16, 11), place: place)
        let f = booking("Tent F", start: day(14), end: day(16, 11), place: place)
        let groups = BookingGrouping.groups([e, f])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].items.map(\.title), ["Tent E", "Tent F"])
        XCTAssertTrue(groups[0].isSiblings)
        XCTAssertEqual(groups[0].siblingsTitle, "2 bookings, one stay")
    }

    func testDifferentTimesDoNotGroup() {
        let place = UUID()
        let a = booking("Tent E", start: day(14), end: day(16), place: place)
        let b = booking("Tent F", start: day(14), end: day(17), place: place)
        XCTAssertEqual(BookingGrouping.groups([a, b]).count, 2)
        let c = booking("Tent G", start: day(15), end: day(16), place: place)
        XCTAssertEqual(BookingGrouping.groups([a, c]).count, 2)
    }

    func testDifferentTypeDoesNotGroup() {
        let a = booking("Stay", start: day(14), address: "1 Main St")
        let b = booking("Dinner", type: .dining, start: day(14), address: "1 Main St")
        XCTAssertEqual(BookingGrouping.groups([a, b]).count, 2)
    }

    func testNoPlaceFallsBackToNormalizedAddress() {
        let a = booking("A", start: day(14), end: day(16), address: "201 Doran Beach Rd,  Bodega Bay")
        let b = booking("B", start: day(14), end: day(16), address: "201 doran beach rd, bodega bay ")
        let c = booking("C", start: day(14), end: day(16), address: "5 Other Rd")
        XCTAssertEqual(BookingGrouping.groups([a, b]).count, 1)
        XCTAssertEqual(BookingGrouping.groups([a, b, c]).count, 2)
    }

    func testNoPlaceAndNoAddressNeverGroups() {
        let a = booking("A", start: day(14), end: day(16))
        let b = booking("B", start: day(14), end: day(16))
        XCTAssertEqual(BookingGrouping.groups([a, b]).count, 2)
    }

    func testUndatedBookingsNeverGroup() {
        let a = booking("A", address: "1 Main St")
        let b = booking("B", address: "1 Main St")
        XCTAssertEqual(BookingGrouping.groups([a, b]).count, 2)
    }

    func testSingleBookingIsUngrouped() {
        let groups = BookingGrouping.groups([booking("Solo", start: day(14))])
        XCTAssertEqual(groups.count, 1)
        XCTAssertFalse(groups[0].isSiblings)
    }

    func testGroupingChangesNothingStored() {
        let place = UUID()
        let input = [booking("E", start: day(14), place: place), booking("F", start: day(14), place: place)]
        let groups = BookingGrouping.groups(input)
        XCTAssertEqual(Set(groups.flatMap(\.items)), Set(input))
    }

    func testOrderIsChronologicalUndatedLastThenSortThenTitle() {
        let late = booking("Late", type: .dining, start: day(20))
        let early = booking("Early", type: .dining, start: day(10))
        let undatedB = booking("B undated", type: .other, sort: 2)
        let undatedA = booking("A undated", type: .other, sort: 1)
        let ordered = BookingGrouping.ordered([undatedB, late, undatedA, early]).map(\.title)
        XCTAssertEqual(ordered, ["Early", "Late", "A undated", "B undated"])
    }

    func testKeyFactsWithEverythingFilled() {
        var r = booking("Doran Tent E", start: day(14), end: day(16, 11), address: "201 Doran Beach Rd")
        r.confirmationNumber = " ABC123 "
        r.costCents = 70937
        r.notes = "\n  \nGate code 4411\nSecond line"
        let f = BookingFacts.make(r, screenshotCount: 2, calendar: cal, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(f.title, "Doran Tent E")
        XCTAssertEqual(f.confirmation, "ABC123")
        XCTAssertEqual(f.address, "201 Doran Beach Rd")
        XCTAssertEqual(f.notesLine, "Gate code 4411")
        XCTAssertNotNil(f.cost)
        XCTAssertNotNil(f.when)
        XCTAssertEqual(f.screenshotCount, 2)
    }

    func testKeyFactsWithMissingFieldsAreNilNotEmpty() {
        var r = booking("", type: .dining)
        r.confirmationNumber = "   "
        r.address = ""
        r.notes = "  \n "
        let f = BookingFacts.make(r)
        XCTAssertEqual(f.title, "Dining")
        XCTAssertNil(f.when)
        XCTAssertNil(f.confirmation)
        XCTAssertNil(f.address)
        XCTAssertNil(f.cost)
        XCTAssertNil(f.notesLine)
        XCTAssertEqual(f.screenshotCount, 0)
    }

    func testWhenTextDropsEndDateOnTheSameDay() {
        let same = BookingFacts.whenText(start: day(14, 9), end: day(14, 11), calendar: cal,
                                         locale: Locale(identifier: "en_US"))
        let multi = BookingFacts.whenText(start: day(14, 9), end: day(16, 11), calendar: cal,
                                          locale: Locale(identifier: "en_US"))
        XCTAssertTrue(same?.contains("→") == true)
        XCTAssertFalse(same?.hasSuffix("Jul 14, 11:00 AM") == true)
        XCTAssertTrue(multi?.contains("Jul 16") == true)
        XCTAssertNil(BookingFacts.whenText(start: nil, end: day(16), calendar: cal))
    }

    func testRelativeTextUsesTheCountdownWording() {
        XCTAssertEqual(BookingFacts.relativeText(start: day(14), end: nil, today: day(14, 8), calendar: cal), "Today")
        XCTAssertEqual(BookingFacts.relativeText(start: day(15), end: nil, today: day(14, 8), calendar: cal), "Tomorrow")
        XCTAssertEqual(BookingFacts.relativeText(start: day(20), end: nil, today: day(14, 8), calendar: cal), "in 6 days")
        XCTAssertNil(BookingFacts.relativeText(start: nil, end: nil, today: day(14), calendar: cal))
    }

    func testDirectionsPrefersTheStoredLinkThenAddress() {
        var r = booking("X", address: "1 Main St, Town")
        XCTAssertEqual(BookingFacts.directionsURL(for: r)?.host, "maps.apple.com")
        r.mapsURL = "https://maps.apple.com/?q=Stored"
        XCTAssertEqual(BookingFacts.directionsURL(for: r)?.absoluteString, "https://maps.apple.com/?q=Stored")
        XCTAssertNil(BookingFacts.directionsURL(for: booking("Y")))
    }

    // MARK: no time (stored as local midnight)

    func testBookingWithoutATimeShowsTheDateOnly() {
        let us = Locale(identifier: "en_US_POSIX")
        XCTAssertFalse(BookingTime.hasTime(day(14, 0), calendar: cal))
        XCTAssertTrue(BookingTime.hasTime(day(14), calendar: cal))
        XCTAssertEqual(BookingFacts.whenText(start: day(14, 0), end: nil, calendar: cal, locale: us), "Jul 14")
        XCTAssertEqual(BookingFacts.whenText(start: day(14, 0), end: day(14, 0), calendar: cal, locale: us), "Jul 14")
        XCTAssertEqual(BookingFacts.whenText(start: day(14, 0), end: day(16, 0), calendar: cal, locale: us),
                       "Jul 14 → Jul 16")
        XCTAssertFalse(BookingTime.text(day(14, 0), weekday: true, calendar: cal, locale: us).contains(":"))
        XCTAssertTrue(BookingTime.text(day(14), calendar: cal, locale: us).contains("3:00"))
    }
}
