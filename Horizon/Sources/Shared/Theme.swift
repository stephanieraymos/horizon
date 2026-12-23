import SwiftUI

enum Theme {
    enum Colors {
        /// Horizon brand — a dusk teal-blue. Matches Assets/AccentColor.
        static let brand = Color.horizonBrand

        /// PeriodCard backdrops (Month / Year). Dark in BOTH light and dark mode ON PURPOSE:
        /// white text and the faint moon/globe glyph sit on them, so they must not adapt.
        static let monthBackdrop = [Color(red: 0.16, green: 0.14, blue: 0.24), Color(red: 0.05, green: 0.05, blue: 0.09)]
        static let yearBackdrop = [Color(red: 0.03, green: 0.15, blue: 0.28), Color(red: 0.02, green: 0.04, blue: 0.10)]

        static let brandAmber = Color(hex: "#F59E0B") ?? .orange

        /// Card / row surface above the grouped background.
        static var card: Color {
            #if os(iOS)
            Color(uiColor: .secondarySystemGroupedBackground)
            #else
            Color(nsColor: .controlBackgroundColor)
            #endif
        }
        /// Page background behind cards.
        static var background: Color {
            #if os(iOS)
            Color(uiColor: .systemGroupedBackground)
            #else
            Color(nsColor: .windowBackgroundColor)
            #endif
        }
        /// Hairline border for cards.
        static let hairline = Color.primary.opacity(0.06)
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let s:  CGFloat = 8
        static let m:  CGFloat = 16
        static let l:  CGFloat = 24
    }
}
