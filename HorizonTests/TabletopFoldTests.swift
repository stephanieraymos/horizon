import XCTest
@testable import Horizon

/// horizon#9: the tabletop trip layout is chosen only from the division region.
final class TabletopFoldTests: XCTestCase {
    private let size = CGSize(width: 951, height: 600)

    func testNoDivisionKeepsTheScrollingPage() {
        XCTAssertNil(TabletopFold(bands: [], in: size))
    }

    func testAHorizontalFoldSplitsAboveAndBelowTheBand() {
        let fold = TabletopFold(bands: [CGRect(x: 0, y: 290, width: 951, height: 20)], in: size)
        XCTAssertEqual(fold, TabletopFold(bands: [CGRect(x: -10, y: 290, width: 980, height: 20)], in: size))
        XCTAssertEqual(fold?.upperHeight, 290)
        XCTAssertEqual(fold?.bandHeight, 20)
    }

    func testAVerticalFoldIsLeftToTheColumns() {
        XCTAssertNil(TabletopFold(bands: [CGRect(x: 465, y: 0, width: 20, height: 600)], in: size))
    }

    func testAFoldTooCloseToAnEdgeIsIgnored() {
        XCTAssertNil(TabletopFold(bands: [CGRect(x: 0, y: 60, width: 951, height: 20)], in: size))
        XCTAssertNil(TabletopFold(bands: [CGRect(x: 0, y: 500, width: 951, height: 20)], in: size))
    }

    func testABandOutsideTheViewIsIgnored() {
        XCTAssertNil(TabletopFold(bands: [CGRect(x: 0, y: 900, width: 951, height: 20)], in: size))
    }
}
