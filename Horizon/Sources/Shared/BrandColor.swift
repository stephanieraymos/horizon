import SwiftUI

// Deliberately no AppShellKit import: the widget target compiles this file too.
enum HorizonBrandHex {
    /// 4.5:1 or better on white and on #F2F2F7 (light), and on #1C1C1E (dark): `KindPaletteTests`.
    static let light: UInt32 = 0x2B769B
    static let dark: UInt32 = 0x338CB8
}

extension Color {
    /// Horizon brand, a dusk teal-blue; light #2B769B, dark #338CB8. Matches Assets/AccentColor.
    static let horizonBrand: Color = {
        func rgb(_ hex: UInt32) -> (Double, Double, Double) {
            (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
        }
        let l = rgb(HorizonBrandHex.light), d = rgb(HorizonBrandHex.dark)
        #if canImport(UIKit)
        return Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? d : l
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? d : l
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #endif
    }()
}
