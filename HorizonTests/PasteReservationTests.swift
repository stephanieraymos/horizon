import XCTest
@testable import Horizon

/// horizon#17: AI reservation drafts — response parsing, blanks stay blank,
/// no price, and only confirmed drafts reach the save path.
final class PasteReservationTests: XCTestCase {
    private let familyID = UUID()
    private let tripID = UUID()

    private func decode(_ json: String) throws -> [ReservationDraft] {
        try JSONDecoder().decode(ReservationDrafter.Response.self, from: Data(json.utf8)).items
    }

    func testDecodesTheFunctionResponse() throws {
        let items = try decode("""
        {"items":[
          {"type":"flight","title":"UA 1158","confirmation_number":"K7XQ2M","start_date":"2027-03-22",
           "start_time":"08:05","end_date":null,"end_time":null,"address":null,
           "details":{"airline":"United","flight_number":"UA 1158","depart_airport":"SFO"}},
          {"type":"lodging","title":"Kaanapali Beach Hotel","confirmation_number":null,"start_date":"2027-03-22",
           "start_time":null,"end_date":"2027-03-29","end_time":null,"address":"2525 Kaanapali Pkwy","details":{}}
        ]}
        """)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].type, .flight)
        XCTAssertEqual(items[0].confirmationNumber, "K7XQ2M")
        XCTAssertEqual(items[0].details, ["airline": "United", "flight_number": "UA 1158", "depart_airport": "SFO"])
        XCTAssertNil(items[0].endDate)
        XCTAssertEqual(items[1].type, .lodging)
        XCTAssertNil(items[1].confirmationNumber)
    }

    func testDecodingIsTolerant() throws {
        let items = try decode("""
        {"items":[{"type":"spaceship","title":"  ","start_date":7,"details":{"airline":null,"room":" 12B "}},{}]}
        """)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].type, .other)
        XCTAssertNil(items[0].title)
        XCTAssertNil(items[0].startDate)
        XCTAssertEqual(items[0].details, ["room": "12B"])
        XCTAssertEqual(items[1].type, .other)
    }

    func testMissingFieldsStayBlankAndNoPriceIsEverSet() throws {
        let items = try decode("""
        {"items":[{"type":"dining","title":"Mama's Fish House","price":250,"cost_cents":25000,
                   "start_date":null,"start_time":"19:30","details":{"airline":"United"}}]}
        """)
        let r = items[0].reservation(familyID: familyID, tripID: tripID)
        XCTAssertEqual(r.title, "Mama's Fish House")
        XCTAssertNil(r.costCents)
        XCTAssertNil(r.confirmationNumber)
        XCTAssertNil(r.address)
        // A time with no date is not placed on a guessed day.
        XCTAssertNil(r.startAt)
        XCTAssertNil(r.endAt)
        // Detail keys that don't belong to the type are dropped.
        XCTAssertEqual(r.details, [:])
        XCTAssertEqual(r.familyID, familyID)
        XCTAssertEqual(r.tripID, tripID)
    }

    func testDateAndTimeBecomeALocalMoment() {
        let cal = Calendar.current
        let d = ReservationDraft.moment(date: "2027-03-22", time: "08:05")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute], [2027, 3, 22, 8, 5])
        let dayOnly = ReservationDraft.moment(date: "2027-03-22", time: nil)!
        XCTAssertEqual(cal.startOfDay(for: dayOnly), dayOnly)
        XCTAssertNil(ReservationDraft.moment(date: nil, time: "08:05"))
        XCTAssertNil(ReservationDraft.moment(date: "next tuesday", time: nil))
    }

    func testOnlyConfirmedDraftsAreHandedToTheSavePath() {
        var review = ReservationDraftReview(drafts: [
            ReservationDraft(type: .flight, title: "Out"),
            ReservationDraft(type: .lodging, title: "Hotel"),
            ReservationDraft(type: .car, title: "Car"),
        ], familyID: familyID, tripID: tripID)
        XCTAssertTrue(review.confirmedReservations.isEmpty, "nothing is confirmed until she ticks it")
        XCTAssertEqual(review.confirmedCount, 0)

        review.items[0].isConfirmed = true
        review.items[2].isConfirmed = true
        XCTAssertEqual(review.confirmedReservations.map(\.title), ["Out", "Car"])
        XCTAssertEqual(review.items.map(\.reservation.sort), [0, 1, 2])
    }

    func testAfterASaveOnlyFailedAndUnconfirmedDraftsRemain() {
        var review = ReservationDraftReview(drafts: [
            ReservationDraft(type: .flight, title: "Out"),
            ReservationDraft(type: .lodging, title: "Hotel"),
            ReservationDraft(type: .car, title: "Car"),
        ], familyID: familyID, tripID: tripID)
        review.items[0].isConfirmed = true
        review.items[2].isConfirmed = true
        let car = review.items[2].reservation
        review.removeSaved(failed: [car])
        XCTAssertEqual(review.items.map(\.reservation.title), ["Hotel", "Car"])
        XCTAssertEqual(review.confirmedReservations.map(\.title), ["Car"], "the failed one stays ticked for a retry")
    }

    func testErrorCodesMapToHerMessages() {
        XCTAssertEqual(ReservationDraftError(code: "credits_exhausted"), .creditsExhausted)
        XCTAssertEqual(ReservationDraftError(code: "rate_limited"), .dailyLimit)
        XCTAssertEqual(ReservationDraftError(code: "one_at_a_time"), .oneAtATime)
        XCTAssertEqual(ReservationDraftError(code: "try_later"), .busy)
        XCTAssertEqual(ReservationDraftError(code: "too_large"), .tooLong)
        XCTAssertEqual(ReservationDraftError(code: "unauthorized"), .signedOut)
        XCTAssertEqual(ReservationDraftError(code: "not_available"), .notAvailable)
        XCTAssertEqual(ReservationDraftError.notAvailable.errorDescription?.contains("not available for this account"), true)
        XCTAssertEqual(ReservationDraftError(code: "refused"), .refused)
        XCTAssertEqual(ReservationDraftError(code: "upstream"), .failed)
        XCTAssertEqual(ReservationDraftError(code: nil), .failed)
        XCTAssertTrue(ReservationDraftError.creditsExhausted.localizedDescription.contains("out of credit"))
        XCTAssertEqual(ReservationDrafter.errorCode(in: Data(#"{"code":"credits_exhausted"}"#.utf8)), "credits_exhausted")
        XCTAssertNil(ReservationDrafter.errorCode(in: Data("<html>".utf8)))
    }
}
