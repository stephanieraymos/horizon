import XCTest
import SwiftUI
@testable import Horizon

/// F1-1 / F1-2: brand and kind colours meet 4.5:1 where they are used as text.
final class KindPaletteTests: XCTestCase {
    private typealias RGB = (r: Double, g: Double, b: Double)
    private func rgb(_ hex: UInt32) -> RGB {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }
    private func luminance(_ c: RGB) -> Double {
        func f(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b)
    }
    private func ratio(_ a: RGB, _ b: RGB) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    private func blend(_ fg: RGB, alpha: Double, over bg: RGB) -> RGB {
        (fg.r * alpha + bg.r * (1 - alpha), fg.g * alpha + bg.g * (1 - alpha), fg.b * alpha + bg.b * (1 - alpha))
    }

    // Light: card #FFFFFF, ground #F2F2F7. Dark: card #1C1C1E, ground #000000.
    private let lightCard = 0xFFFFFF as UInt32, lightGround = 0xF2F2F7 as UInt32
    private let darkCard = 0x1C1C1E as UInt32, darkGround = 0x000000 as UInt32

    func testBrandContrast() {
        XCTAssertEqual(HorizonBrandHex.light, 0x2B769B)
        XCTAssertEqual(HorizonBrandHex.dark, 0x338CB8)
        XCTAssertGreaterThanOrEqual(ratio(rgb(HorizonBrandHex.light), rgb(0xFFFFFF)), 4.5)
        XCTAssertGreaterThanOrEqual(ratio(rgb(HorizonBrandHex.light), rgb(lightGround)), 4.5)
        XCTAssertGreaterThanOrEqual(ratio(rgb(HorizonBrandHex.dark), rgb(darkCard)), 4.5)
    }

    func testEveryKindMeetsContrastInLightAndDark() {
        var report: [String] = []
        for kind in DataKind.allCases {
            let h = kind.hex
            let lc = rgb(h.light), dc = rgb(h.dark)
            let lightTint = blend(lc, alpha: DataKind.tintPercentLight / 100, over: rgb(lightCard))
            let darkTint = blend(dc, alpha: DataKind.tintPercentDark / 100, over: rgb(darkCard))
            let rs: [(String, Double)] = [
                ("light card", ratio(lc, rgb(lightCard))), ("light ground", ratio(lc, rgb(lightGround))),
                ("light tint", ratio(lc, lightTint)),
                ("dark card", ratio(dc, rgb(darkCard))), ("dark ground", ratio(dc, rgb(darkGround))),
                ("dark tint", ratio(dc, darkTint)),
            ]
            report.append("\(kind.rawValue): " + rs.map { "\($0.0) \(String(format: "%.2f", $0.1))" }.joined(separator: ", "))
            for (name, r) in rs {
                XCTAssertGreaterThanOrEqual(r, 4.5, "\(kind.rawValue) on \(name) is \(r)")
            }
        }
        print("KindPalette contrast ratios:\n" + report.joined(separator: "\n"))
    }

    func testTripPageKindsAreDistinct() {
        let light = DataKind.tripPageKinds.map(\.hex.light)
        let dark = DataKind.tripPageKinds.map(\.hex.dark)
        XCTAssertEqual(Set(light).count, light.count)
        XCTAssertEqual(Set(dark).count, dark.count)
    }

    func testEveryKindHasASymbolAndHomeKindsReuseHues() {
        for kind in DataKind.allCases { XCTAssertFalse(kind.symbol.isEmpty) }
        XCTAssertEqual(DataKind.countdown.hex.light, DataKind.people.hex.light)
        XCTAssertEqual(DataKind.date.hex.dark, DataKind.parks.hex.dark)
    }
}
