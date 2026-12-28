#if DEBUG
import XCTest
@testable import Horizon

/// F1: `-HorizonDemoState` and `-HorizonDemoRoute` parsing (no simulator needed).
final class DemoRouteTests: XCTestCase {
    func testStates() {
        XCTAssertEqual(DemoMode.parseState(["-HorizonDemo", "-HorizonDemoState", "loading"]), .loading)
        XCTAssertEqual(DemoMode.parseState(["-HorizonDemoState", "FAILED"]), .failed)
        XCTAssertEqual(DemoMode.parseState(["-HorizonDemoState", "empty"]), .empty)
        XCTAssertNil(DemoMode.parseState(["-HorizonDemoState", "nonsense"]))
        XCTAssertNil(DemoMode.parseState(["-HorizonDemoState"]))
        XCTAssertNil(DemoMode.parseState(["-HorizonDemo"]))
    }

    func testChildRole() {
        XCTAssertEqual(DemoMode.parseChildRole(["-HorizonDemoRole", "child"]), .child)
        XCTAssertEqual(DemoMode.parseChildRole(["-HorizonDemoRole", "child-trips"]), .childTrips)
        XCTAssertNil(DemoMode.parseChildRole(["-HorizonDemoRole", "admin"]))
        XCTAssertNil(DemoMode.parseChildRole(["-HorizonDemo"]))
    }

    func testHomeRoute() {
        XCTAssertEqual(DemoMode.parseRoute(["-HorizonDemoRoute", "home"]), .home)
        XCTAssertNil(DemoMode.parseRoute(["-HorizonDemo"]))
        XCTAssertNil(DemoMode.parseRoute(["-HorizonDemoRoute"]))
    }

    func testTripRouteWithAndWithoutTab() {
        XCTAssertEqual(DemoMode.parseRoute(["-HorizonDemoRoute", "trip:Maui"]), .trip(name: "Maui", tab: nil))
        XCTAssertEqual(DemoMode.parseRoute(["-HorizonDemoRoute", "trip:Tahoe weekend:money"]),
                       .trip(name: "Tahoe weekend", tab: .money))
        for tab in DemoMode.TripTab.allCases {
            XCTAssertEqual(DemoMode.parseRoute(["-HorizonDemoRoute", "trip:Maui:\(tab.rawValue)"]),
                           .trip(name: "Maui", tab: tab))
        }
    }

    func testBadRoutesAreIgnored() {
        XCTAssertNil(DemoMode.parseRoute(["-HorizonDemoRoute", "trip:"]))
        XCTAssertNil(DemoMode.parseRoute(["-HorizonDemoRoute", "trip:Maui:nosuchtab"]))
        XCTAssertNil(DemoMode.parseRoute(["-HorizonDemoRoute", "settings"]))
    }
}
#endif
