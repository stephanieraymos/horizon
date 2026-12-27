import XCTest
@testable import Horizon

/// T1: the trip page's tab model, the remembered selection and the header rules.
@MainActor
final class TripPageTabTests: XCTestCase {
    func testFiveTabsInOrderForEveryKind() {
        XCTAssertEqual(TripPageTab.allCases, [.overview, .itinerary, .pack, .money, .files])
        for kind in PlanKind.allCases {
            XCTAssertEqual(TripPageTab.tabs(for: kind), TripPageTab.allCases)
        }
        XCTAssertEqual(TripPageTab.pack.title, "Packing and to-dos")
        XCTAssertEqual(TripPageTab.files.title, "Notes and files")
        XCTAssertFalse(TripPageTab.overview.needsDetail)
        XCTAssertTrue(TripPageTab.itinerary.needsDetail)
    }

    func testDefaultIsOverviewEvenForAFinishedTrip() {
        XCTAssertEqual(TripPageTab.initial(remembered: nil), .overview)
        let continuity = ShellContinuity()
        var done = Trip(familyID: UUID(), name: "Last year", status: .done)
        done.departDate = Calendar.current.date(byAdding: .day, value: -400, to: Date())
        XCTAssertEqual(continuity.tripTab(for: done.id), .overview)
    }

    func testSelectionIsRememberedPerTripAndSurvivesEditorsAndPushes() {
        let continuity = ShellContinuity()
        let a = UUID(), b = UUID()
        continuity.setTripTab(.money, for: a)
        continuity.setTripTab(.files, for: b)
        XCTAssertEqual(continuity.tripTab(for: a), .money)
        XCTAssertEqual(continuity.tripTab(for: b), .files)

        // What a fold or sidebar swap touches must not reset it.
        continuity.present(.editTrip(Trip(familyID: UUID(), name: "Maui")))
        continuity.editorDidDismiss()
        continuity.clearPushes(in: .home)
        continuity.openTrip = nil
        XCTAssertEqual(continuity.tripTab(for: a), .money)
    }

    func testAnAccountChangeForgetsTheTabs() {
        let continuity = ShellContinuity()
        let id = UUID()
        continuity.setTripTab(.itinerary, for: id)
        continuity.resetForAccountChange()
        XCTAssertEqual(continuity.tripTab(for: id), .overview)
    }

    func testTabsMatchTheDemoRouteNames() {
        #if DEBUG
        for tab in DemoMode.TripTab.allCases {
            XCTAssertNotNil(TripPageTab(rawValue: tab.rawValue))
        }
        XCTAssertEqual(DemoMode.TripTab.allCases.count, TripPageTab.allCases.count)
        #endif
    }

    func testOneDayPlanRule() {
        let cal = Calendar.current
        let day = cal.date(from: DateComponents(year: 2027, month: 3, day: 5, hour: 9))!
        let sameDayLater = cal.date(from: DateComponents(year: 2027, month: 3, day: 5, hour: 22))!
        let nextDay = cal.date(from: DateComponents(year: 2027, month: 3, day: 6))!
        XCTAssertTrue(TripHeaderRules.isOneDay(depart: day, return: nil))
        XCTAssertTrue(TripHeaderRules.isOneDay(depart: day, return: sameDayLater))
        XCTAssertFalse(TripHeaderRules.isOneDay(depart: day, return: nextDay))
        XCTAssertFalse(TripHeaderRules.isOneDay(depart: nil, return: nil), "undated is not a one-day plan")
    }
}
