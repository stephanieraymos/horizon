import AppIntents
import XCTest
@testable import Horizon

/// horizon#6: the decisions behind the App Intents, with a fixed calendar and today.
final class IntentLogicTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    private let family = UUID()

    private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
    }
    /// Wednesday 2027-03-10, mid-afternoon.
    private var today: Date { day(2027, 3, 10, hour: 15) }

    private func trip(_ name: String, _ depart: Date?, _ ret: Date? = nil,
                      archived: Bool = false, destination: String? = nil) -> Trip {
        Trip(familyID: family, name: name, destination: destination,
             departDate: depart, returnDate: ret, archived: archived)
    }

    // MARK: Next trip

    func testNextTripSkipsPastArchivedAndSomeday() {
        let trips = [
            trip("Past", day(2027, 2, 1), day(2027, 2, 5)),
            trip("Archived", day(2027, 3, 12), archived: true),
            trip("Someday", nil),
            trip("Later", day(2027, 4, 1)),
            trip("Soon", day(2027, 3, 15), day(2027, 3, 18)),
        ]
        guard case .upcoming(let t, let away) = IntentLogic.nextTrip(in: trips, today: today, calendar: cal) else {
            return XCTFail("expected an upcoming trip")
        }
        XCTAssertEqual(t.name, "Soon")
        XCTAssertEqual(away, 5)
        XCTAssertEqual(IntentLogic.nextTripDialog(.upcoming(t, daysAway: 5)), "Soon is in 5 days.")
        XCTAssertEqual(IntentLogic.nextTripDialog(.upcoming(t, daysAway: 160)), "Soon is in 5 months.")
        XCTAssertEqual(IntentLogic.nextTripDialog(.upcoming(t, daysAway: 1)), "Soon is tomorrow.")
    }

    func testATripUnderwayWinsAndCountsDaysLeft() {
        let trips = [trip("Next", day(2027, 3, 20)), trip("Now", day(2027, 3, 8), day(2027, 3, 13))]
        guard case .underway(let t, let left) = IntentLogic.nextTrip(in: trips, today: today, calendar: cal) else {
            return XCTFail("expected the trip underway")
        }
        XCTAssertEqual(t.name, "Now")
        XCTAssertEqual(left, 3)
        XCTAssertEqual(IntentLogic.nextTripDialog(.underway(t, daysLeft: 0), calendar: cal), "You're on Now, day 6 of 6.")
        let mid = trip("Maui", day(2027, 3, 8), day(2027, 3, 10))
        XCTAssertEqual(IntentLogic.nextTripDialog(.underway(mid, daysLeft: 1), calendar: cal), "You're on Maui, day 2 of 3.")
    }

    func testASameDayTripWithNoReturnIsUnderwayToday() {
        let next = IntentLogic.nextTrip(in: [trip("Dinner", day(2027, 3, 10))], today: today, calendar: cal)
        guard case .underway(_, let left) = next else { return XCTFail("expected underway") }
        XCTAssertEqual(left, 0)
    }

    func testNoTripsSaysSo() {
        XCTAssertEqual(IntentLogic.nextTrip(in: [trip("Someday", nil)], today: today, calendar: cal), .none)
        XCTAssertEqual(IntentLogic.nextTripDialog(.none), "Nothing is planned yet.")
    }

    // MARK: Weather window

    func testWeatherWindowClampsToTodayAndTheForecastRange() {
        // Underway: starts today, not on the (past) departure day.
        XCTAssertEqual(IntentLogic.weatherWindow(depart: day(2027, 3, 8), ret: day(2027, 3, 12), today: today,
                                                 forecastDays: 16, calendar: cal),
                       .forecast(start: day(2027, 3, 10), end: day(2027, 3, 12)))
        // Runs past the 16th forecast day (03-25): cut there.
        XCTAssertEqual(IntentLogic.weatherWindow(depart: day(2027, 3, 20), ret: day(2027, 4, 2), today: today,
                                                 forecastDays: 16, calendar: cal),
                       .forecast(start: day(2027, 3, 20), end: day(2027, 3, 25)))
        // Single day, no return.
        XCTAssertEqual(IntentLogic.weatherWindow(depart: day(2027, 3, 25), ret: nil, today: today,
                                                 forecastDays: 16, calendar: cal),
                       .forecast(start: day(2027, 3, 25), end: day(2027, 3, 25)))
    }

    func testWeatherWindowRefusals() {
        XCTAssertEqual(IntentLogic.weatherWindow(depart: nil, ret: nil, today: today, calendar: cal), .noDates)
        XCTAssertEqual(IntentLogic.weatherWindow(depart: day(2027, 3, 1), ret: day(2027, 3, 9), today: today,
                                                 calendar: cal), .past)
        // First forecastable day is 03-25; a 03-26 departure is one day too far.
        XCTAssertEqual(IntentLogic.weatherWindow(depart: day(2027, 3, 26), ret: nil, today: today,
                                                 forecastDays: 16, calendar: cal), .tooFar(daysUntilAvailable: 1))
        XCTAssertEqual(IntentLogic.weatherWindow(depart: day(2027, 6, 3), ret: nil, today: today,
                                                 forecastDays: 16, calendar: cal), .tooFar(daysUntilAvailable: 70))
    }

    func testWeatherDialog() {
        let d1 = DailyWeather(date: day(2027, 3, 10), tempMax: 71.6, tempMin: 52.2, precipProbability: 10, code: 0)
        let d2 = DailyWeather(date: day(2027, 3, 11), tempMax: 65, tempMin: 49.6, precipProbability: 60, code: 61)
        XCTAssertEqual(IntentLogic.weatherDialog(place: "Anaheim", days: [d1]), "Anaheim: clear, 72° / 52°.")
        XCTAssertEqual(IntentLogic.weatherDialog(place: "Anaheim", days: [d1, d2]),
                       "Anaheim over 2 days: highs up to 72°, lows down to 50°. Up to 60% chance of rain.")
        XCTAssertEqual(IntentLogic.weatherDialog(place: "Anaheim", days: []), "No forecast came back for Anaheim.")
    }

    // MARK: Capture

    func testCaptureIsOneTrimmedLine() {
        XCTAssertEqual(IntentLogic.checkCapture("  sunscreen \n"), .ok("sunscreen"))
        XCTAssertEqual(IntentLogic.checkCapture("book\n  the rental"), .ok("book the rental"))
        XCTAssertEqual(IntentLogic.checkCapture("milk, eggs"), .ok("milk, eggs"))
        XCTAssertEqual(IntentLogic.checkCapture(" \n\t "), .empty)
        XCTAssertEqual(IntentLogic.checkCapture(String(repeating: "a", count: 200)), .ok(String(repeating: "a", count: 200)))
        XCTAssertEqual(IntentLogic.checkCapture(String(repeating: "a", count: 201)), .tooLong)
    }

    // MARK: Entities

    func testSuggestionsAreOrderedAndBounded() {
        var trips = [
            trip("Old", day(2026, 1, 1)),
            trip("Older", day(2025, 1, 1)),
            trip("b someday", nil),
            trip("A someday", nil),
            trip("Archived", day(2027, 3, 20), archived: true),
            trip("Second", day(2027, 5, 1)),
            trip("First", day(2027, 3, 12)),
            trip("Now", day(2027, 3, 9), day(2027, 3, 11)),
        ]
        XCTAssertEqual(IntentLogic.suggestedTrips(trips, today: today, calendar: cal).map(\.name),
                       ["Now", "First", "Second", "A someday", "b someday", "Old", "Older"])
        for i in 0..<120 { trips.append(trip("T\(i)", day(2027, 4, 1))) }
        XCTAssertEqual(IntentLogic.suggestedTrips(trips, today: today, calendar: cal).count, IntentLogic.suggestionLimit)
        XCTAssertEqual(IntentLogic.suggestedTrips(trips, today: today, limit: 3, calendar: cal).count, 3)
    }

    func testMatchingSearchesNameAndDestination() {
        let trips = [trip("Spring break", day(2027, 4, 1), destination: "Anaheim"),
                     trip("Tahoe", day(2027, 5, 1)),
                     trip("Hidden", day(2027, 6, 1), archived: true, destination: "Anaheim")]
        XCTAssertEqual(IntentLogic.matchingTrips(trips, text: "anah", today: today, calendar: cal).map(\.name),
                       ["Spring break"])
        XCTAssertEqual(IntentLogic.matchingTrips(trips, text: "TAHOE", today: today, calendar: cal).map(\.name),
                       ["Tahoe"])
        XCTAssertEqual(IntentLogic.matchingTrips(trips, text: "  ", today: today, calendar: cal).count, 2)
    }

    func testTripEntityCarriesNoMoreThanItsTitleAndSubtitle() {
        let t = trip("Disneyland", day(2027, 6, 3), destination: "Anaheim")
        let e = TripEntity(trip: t)
        XCTAssertEqual(e.id, t.id)
        XCTAssertEqual(e.name, "Disneyland")
        XCTAssertTrue(e.subtitle?.hasPrefix("Anaheim · ") ?? false, e.subtitle ?? "nil")
        XCTAssertNil(TripEntity(trip: trip("Someday", nil)).subtitle)
        XCTAssertEqual(TripEntity(trip: t, destinationName: "Disneyland Resort").subtitle?.hasPrefix("Disneyland Resort"), true)
    }

    // MARK: Session gate (review item 2)

    func testOnlyNoOrDeadSessionIsSignedOut() {
        XCTAssertEqual(IntentLogic.sessionGate(resolved: false, sessionUnavailable: false, signedIn: false, sessionDead: false), .notReady)
        XCTAssertEqual(IntentLogic.sessionGate(resolved: true, sessionUnavailable: false, signedIn: false, sessionDead: false), .signedOut)
        XCTAssertEqual(IntentLogic.sessionGate(resolved: true, sessionUnavailable: false, signedIn: true, sessionDead: true), .signedOut)
        // Valid or offline: go on and load; a failed load is not "signed out".
        XCTAssertEqual(IntentLogic.sessionGate(resolved: true, sessionUnavailable: false, signedIn: true, sessionDead: false), .proceed)
        XCTAssertFalse(IntentLogic.dataLoaded(hasFamily: false, tripsLoaded: true))
        XCTAssertFalse(IntentLogic.dataLoaded(hasFamily: true, tripsLoaded: false))
        XCTAssertTrue(IntentLogic.dataLoaded(hasFamily: true, tripsLoaded: true))
    }

    /// Offline launch with an expired token: `initialSession` is nil but the session is
    /// still stored. That is a load failure, answered at once, never "sign in".
    func testStoredButUnrefreshedSessionIsALoadFailureNotSignedOut() {
        XCTAssertEqual(IntentLogic.sessionGate(resolved: true, sessionUnavailable: true, signedIn: false, sessionDead: false),
                       .unavailable)
        // Still waiting on the launch read: not ready, whatever the flag says.
        XCTAssertEqual(IntentLogic.sessionGate(resolved: false, sessionUnavailable: true, signedIn: false, sessionDead: false),
                       .notReady)
        // A later refresh signed her in: proceed as normal.
        XCTAssertEqual(IntentLogic.sessionGate(resolved: true, sessionUnavailable: true, signedIn: true, sessionDead: false),
                       .proceed)
    }

    // MARK: Duplicate guard (review item 5)

    func testIdenticalAddWithinAMinuteIsRefused() {
        var recent = IntentLogic.RecentAdds()
        let tripA = UUID(), tripB = UUID()
        let k = IntentLogic.RecentAdds.key(tripID: tripA, list: "todo", title: "Buy sunscreen")
        XCTAssertTrue(recent.reserve(k, now: today))
        // Same trip, list and title (case/space-insensitive) 30 s later: refused.
        let again = IntentLogic.RecentAdds.key(tripID: tripA, list: "todo", title: "  buy SUNSCREEN ")
        XCTAssertFalse(recent.reserve(again, now: today.addingTimeInterval(30)))
        // Another trip, another list or another title: allowed.
        XCTAssertTrue(recent.reserve(IntentLogic.RecentAdds.key(tripID: tripB, list: "todo", title: "Buy sunscreen"), now: today.addingTimeInterval(31)))
        XCTAssertTrue(recent.reserve(IntentLogic.RecentAdds.key(tripID: tripA, list: "packing", title: "Buy sunscreen"), now: today.addingTimeInterval(32)))
        XCTAssertTrue(recent.reserve(IntentLogic.RecentAdds.key(tripID: tripA, list: "todo", title: "Buy hats"), now: today.addingTimeInterval(33)))
        // After the window: allowed again.
        XCTAssertTrue(recent.reserve(k, now: today.addingTimeInterval(61)))
    }

    func testAFailedSaveReleasesTheReservation() {
        var recent = IntentLogic.RecentAdds()
        let k = IntentLogic.RecentAdds.key(tripID: UUID(), list: "todo", title: "Passports")
        XCTAssertTrue(recent.reserve(k, now: today))
        recent.release(k)
        XCTAssertTrue(recent.reserve(k, now: today.addingTimeInterval(5)), "a retry after a failed save must go through")
    }

    // MARK: Intent saves don't also raise the in-app alert (review item 5)

    @MainActor func testIntentStoreFailureDoesNotReachActionErrors() {
        let errors = ActionErrors.shared
        let original = errors.presenter
        var shown: [String] = []
        errors.presenter = { shown.append($0) }
        defer { errors.presenter = original; errors.clear() }
        errors.clear()

        let store = TripDetailStore(tripID: UUID())
        store.reportsFailures = false
        store.failed("add the to-do", URLError(.notConnectedToInternet))
        XCTAssertTrue(shown.isEmpty)
        XCTAssertNil(errors.message)
        XCTAssertNotNil(store.errorMessage)

        // The in-app default still reports.
        let inApp = TripDetailStore(tripID: UUID())
        inApp.failed("add the to-do", URLError(.notConnectedToInternet))
        XCTAssertEqual(shown.count, 1)
    }

    func testAddToTripRequiresAuthentication() {
        XCTAssertEqual(String(describing: AddToTripIntent.authenticationPolicy),
                       String(describing: IntentAuthenticationPolicy.requiresAuthentication))
    }
}
