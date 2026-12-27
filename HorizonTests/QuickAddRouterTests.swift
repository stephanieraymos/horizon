import XCTest
@testable import Horizon

/// Q1: which kind the quick-add field creates per tab, and what an empty title does.
final class QuickAddRouterTests: XCTestCase {
    private func kind(_ text: String, _ tab: TripPageTab, travel: Bool = true) -> QuickAddKind? {
        QuickAddRouter.route(text, tab: tab, isTravel: travel)?.kind
    }

    func testEmptyAndWhitespaceCreateNothing() {
        for tab in TripPageTab.allCases {
            XCTAssertNil(QuickAddRouter.route("", tab: tab, isTravel: true))
            XCTAssertNil(QuickAddRouter.route("  \n ", tab: tab, isTravel: true))
        }
        XCTAssertNil(QuickAddRouter.route("pack:", tab: .pack, isTravel: true))
        XCTAssertNil(QuickAddRouter.route("todo:   ", tab: .pack, isTravel: true))
        XCTAssertNil(QuickAddRouter.routeForced(.packing, "   "))
    }

    func testPerTabDefaults() {
        XCTAssertEqual(kind("Sunscreen", .pack), .packing)
        XCTAssertEqual(kind("Sunscreen", .pack, travel: false), .todo)
        XCTAssertEqual(kind("Book rental car", .pack), .todo)
        XCTAssertEqual(kind("Visit the museum", .itinerary), .activity)
        XCTAssertEqual(kind("Dinner: Joe's", .itinerary), .meal)
        XCTAssertEqual(kind("Hotel confirmation", .itinerary), .booking)
        XCTAssertEqual(kind("Taxi", .money), .expense)
        XCTAssertEqual(kind("Remember the tickets", .overview), .todo)
        XCTAssertEqual(kind("Ideas for day two", .files), .note)
    }

    func testAmountMakesAnExpenseOnAnyTab() {
        let r = QuickAddRouter.route("Lunch $12.50", tab: .pack, isTravel: true)
        XCTAssertEqual(r?.kind, .expense)
        XCTAssertEqual(r?.amount, 12.5)
        XCTAssertEqual(r?.title, "Lunch")
        XCTAssertEqual(QuickAddRouter.route("$8", tab: .overview, isTravel: true)?.title, "Expense")
        XCTAssertNil(QuickAddRouter.route("Sunscreen", tab: .pack, isTravel: true)?.amount)
    }

    func testPrefixesForceAKindAndAreStripped() {
        XCTAssertEqual(QuickAddRouter.route("note: call mum", tab: .pack, isTravel: true),
                       QuickAddRoute(kind: .note, title: "call mum"))
        XCTAssertEqual(QuickAddRouter.route("NOTE:", tab: .money, isTravel: true)?.kind, .note)
        XCTAssertEqual(QuickAddRouter.route("pack: hat", tab: .money, isTravel: true),
                       QuickAddRoute(kind: .packing, title: "hat"))
        XCTAssertEqual(QuickAddRouter.route("todo: renew passport", tab: .itinerary, isTravel: true)?.kind, .todo)
    }

    func testLinksAreRecognised() {
        XCTAssertEqual(kind("https://example.com/a", .pack), .link)
        XCTAssertEqual(kind("www.example.com", .itinerary), .link)
        XCTAssertNotEqual(kind("see www.example.com later", .files), .link)
    }

    func testForcedKindKeepsTheTextAsTitle() {
        XCTAssertEqual(QuickAddRouter.routeForced(.todo, " Pay deposit "), QuickAddRoute(kind: .todo, title: "Pay deposit"))
        XCTAssertEqual(QuickAddRouter.routeForced(.expense, "Taxi $20")?.amount, 20)
    }

    func testAmountsWithThousandsAndDecimals() {
        func parsed(_ t: String) -> (Double?, String) { QuickAddRouter.amountAndTitle(t) }
        XCTAssertEqual(parsed("Hotel $1,250").0, 1250)
        XCTAssertEqual(parsed("Hotel $1,250").1, "Hotel")
        XCTAssertEqual(parsed("$1,250.50 hotel").0, 1250.5)
        XCTAssertEqual(parsed("$1,250.50 hotel").1, "hotel")
        XCTAssertEqual(parsed("$12.5").0, 12.5)
        XCTAssertEqual(parsed("$0.99").0, 0.99)
        XCTAssertEqual(parsed("Rent $1200").0, 1200)
        XCTAssertEqual(parsed("Rent $1200").1, "Rent")
        XCTAssertEqual(parsed("$12,5").0, 12.5)          // a decimal comma
        XCTAssertEqual(parsed("$1,200").0, 1200)
        XCTAssertNil(parsed("no money here").0)
    }
}
