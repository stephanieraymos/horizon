import XCTest
@testable import Horizon

final class DateUpsertTests: XCTestCase {
    private func date(movieID: UUID?) -> DateNight {
        DateNight(id: UUID(), familyID: UUID(), title: "Dune", category: "Activity", estCost: nil,
                  notes: nil, ideaOnly: true, scheduledAt: nil, rating: nil, reviewNotes: nil,
                  photoURL: nil, movieID: movieID, createdBy: nil, createdAt: Date(), updatedAt: Date())
    }

    private func body(_ date: DateNight, movieChanged: Bool) throws -> [String: Any] {
        let data = try JSONEncoder().encode(DateUpsert(date: date, movieChanged: movieChanged))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testUnchangedMovieIsOmitted() throws {
        XCTAssertNil(try body(date(movieID: UUID()), movieChanged: false)["movie_id"])
        XCTAssertNil(try body(date(movieID: nil), movieChanged: false)["movie_id"])
    }

    func testPickedMovieIsSentAndClearedMovieIsNull() throws {
        let id = UUID()
        XCTAssertEqual(try body(date(movieID: id), movieChanged: true)["movie_id"] as? String, id.uuidString)
        XCTAssertTrue(try body(date(movieID: nil), movieChanged: true)["movie_id"] is NSNull)
    }

    /// Nil fields stay out of the body, and Popcorn's columns are never sent,
    /// even for a row that was decoded with them set.
    func testPopcornColumnsAreNeverSent() throws {
        let json = """
        {"id":"\(UUID())","family_id":"\(UUID())","title":"Dune","idea_only":false,
         "with_person_ids":["\(UUID())"],"prep_movie_ids":["\(UUID())"],"prep_prompted_at":0,
         "created_at":0,"updated_at":0}
        """
        let decoded = try JSONDecoder().decode(DateNight.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.withPersonIDs.count, 1)
        XCTAssertEqual(decoded.prepMovieIDs.count, 1)
        XCTAssertNotNil(decoded.prepPromptedAt)
        XCTAssertEqual(Set(try body(decoded, movieChanged: false).keys),
                       ["id", "family_id", "title", "idea_only"])
    }

    func testPickerSectionsPlaceEachMovieOnce() {
        let today = Date()
        func released(_ days: Int) -> Date { Calendar.current.date(byAdding: .day, value: days, to: today)! }
        let soon = DateMovie(title: "Soon", releaseDate: released(30), status: "want", watcherIDs: [UUID()])
        let wanted = DateMovie(title: "Wanted", releaseDate: released(-400), status: "want", watcherIDs: [UUID()])
        let unassigned = DateMovie(title: "Unassigned", status: "want")
        let far = DateMovie(title: "Far", releaseDate: released(200))
        let s = DateMovie.pickerSections([soon, wanted, unassigned, far], today: today)
        XCTAssertEqual(s.inTheaters, [soon])
        XCTAssertEqual(s.wanted, [wanted])
        XCTAssertEqual(s.rest, [unassigned, far])
    }
}
