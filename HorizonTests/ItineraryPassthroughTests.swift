import XCTest
@testable import Horizon

/// Keys another app writes into an activity survive every Horizon write path.
@MainActor
final class ItineraryPassthroughTests: XCTestCase {
    private let trip = UUID()
    private let extras: [String: JSONValue] = [
        "x_string": .string("hi"), "x_number": .int(7), "x_bool": .bool(true),
        "x_object": .object(["a": .int(1)]), "x_array": .array([.string("b"), .double(2.5)]),
    ]

    private func decoded(_ id: UUID = UUID(), title: String = "Hike", reservation: UUID? = nil) throws -> ItineraryActivity {
        let link = reservation.map { "\"reservation_id\":\"\($0.uuidString)\"," } ?? ""
        let json = """
        {"id":"\(id.uuidString)","title":"\(title)","time":"9:00 AM",\(link)
         "x_string":"hi","x_number":7,"x_bool":true,"x_object":{"a":1},"x_array":["b",2.5]}
        """
        return try JSONDecoder().decode(ItineraryActivity.self, from: Data(json.utf8))
    }

    private func written(_ a: ItineraryActivity) throws -> [String: JSONValue] {
        try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(a))
    }

    private func assertKeeps(_ a: ItineraryActivity, file: StaticString = #filePath, line: UInt = #line) throws {
        let out = try written(a)
        for (key, value) in extras { XCTAssertEqual(out[key], value, key, file: file, line: line) }
    }

    func testDecodeKeepsUnknownKeysAndKnownOnesStayModelled() throws {
        let a = try decoded()
        XCTAssertEqual(a.extra, extras)
        XCTAssertEqual(a.time, "9:00 AM")
        try assertKeeps(a)
        XCTAssertNil(try written(a)["done"], "a nil known key is still omitted")
    }

    func testEditKeepsThem() throws {
        var a = try decoded()
        a.title = "New title"; a.notes = "n"; a.time = nil; a.costCents = 100
        try assertKeeps(a)
    }

    func testTickDoneKeepsThem() throws {
        let a = try decoded()
        let day = ItineraryDay(tripID: trip, dayDate: Date(), activities: [a])
        let change = try XCTUnwrap(ItineraryEdit.settingDone(in: [day], activityID: a.id, done: nil))
        try assertKeeps(change.days[0].activities[0])
    }

    func testMoveAndReorderKeepThem() throws {
        var a = try decoded()
        a.sort = nil
        try assertKeeps(a)
        a.sort = 3
        try assertKeeps(a)
        let day = ItineraryDay(tripID: trip, dayDate: Date(), activities: [a])
        try assertKeeps(ItineraryDisplay.timeline(days: [day])[0].entries[0].activity)
    }

    func testCopyToAnotherDayKeepsThem() throws {
        let a = try decoded(title: "Breakfast: Diner")
        try assertKeeps(ItineraryDisplay.copy(of: a, dayOffset: 1))
        try assertKeeps(ItineraryDisplay.copy(of: a, dayOffset: -1))
    }

    func testBookingSyncCarriesThemOntoFreshRows() throws {
        let res = UUID()
        let old = try decoded(title: "Check-in: Inn", reservation: res)
        let new = [ItineraryActivity(title: "Check-in: Inn Renamed", reservationID: res),
                   ItineraryActivity(title: "Check-out: Inn Renamed", reservationID: res)]
        let out = ItineraryEdit.carryingExtra(from: [old], to: new)
        try assertKeeps(out[0])
        XCTAssertTrue(out[1].extra.isEmpty, "the check-out had no keys of its own")
    }

    func testBookingTypeChangeFallsBackToPosition() throws {
        let res = UUID()
        let old = try decoded(title: "Check-in: Inn", reservation: res)
        let out = ItineraryEdit.carryingExtra(from: [old], to: [ItineraryActivity(title: "Depart: Inn", reservationID: res)])
        try assertKeeps(out[0])
    }

    func testDayRowEncodeKeepsThem() throws {
        let day = ItineraryDay(tripID: trip, dayDate: Date(), activities: [try decoded()])
        let back = try JSONDecoder().decode(ItineraryDay.self, from: JSONEncoder().encode(day))
        try assertKeeps(back.activities[0])
    }
}
