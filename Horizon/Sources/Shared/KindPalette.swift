import SwiftUI

/// What a piece of data IS, and so what colour and icon it wears ("colour means data",
/// redesign F1). Vivid palette from trip-page-mockups.html / home-mockups.html. Hex values
/// stay as plain data so `KindPaletteTests` can compute WCAG contrast on them.
enum DataKind: String, CaseIterable, Identifiable {
    case itinerary, booking, parks, place, weather, packing, todo, doc, money, note, photo, people
    /// Home only: reuse the people / parks hues.
    case countdown, date

    var id: String { rawValue }

    /// The kinds that share the trip page, which must all be told apart.
    static let tripPageKinds: [DataKind] = [.itinerary, .booking, .parks, .place, .weather, .packing,
                                            .todo, .doc, .money, .note, .photo, .people]

    /// (light, dark) as 0xRRGGBB.
    var hex: (light: UInt32, dark: UInt32) {
        switch self {
        case .itinerary: (0x106894, 0x34ACE8)
        case .booking:   (0x6639EF, 0xAD94F6)
        case .parks:     (0xB30F82, 0xF473CD)
        case .place:     (0x066D65, 0x09B4A6)
        case .weather:   (0x154DF3, 0x83A0F8)
        case .packing:   (0x097135, 0x0FB956)
        case .todo:      (0xA84004, 0xFA7F38)
        case .doc:       (0x5B6373, 0x9DA4B2)
        case .money:     (0x7D5D03, 0xD09A05)
        case .note:      (0x4C6B0C, 0x7EB314)
        case .photo:     (0xBE0F2C, 0xF57E92)
        case .people:    (0x9A1CC4, 0xD384ED)
        case .countdown: DataKind.people.hex
        case .date:      DataKind.parks.hex
        }
    }

    /// Tint strength over the card, in percent.
    static let tintPercentLight = 13.0
    static let tintPercentDark = 22.0

    var symbol: String {
        switch self {
        case .itinerary: "calendar"
        case .booking:   "ticket"
        case .parks:     "figure.wave"
        case .place:     "mappin.and.ellipse"
        case .weather:   "cloud.sun"
        case .packing:   "bag"
        case .todo:      "checkmark.circle"
        case .doc:       "doc"
        case .money:     "wallet.bifold"
        case .note:      "note.text"
        case .photo:     "photo"
        case .people:    "person.2"
        case .countdown: "hourglass"
        case .date:      "heart"
        }
    }

    var label: String {
        switch self {
        case .itinerary: "Itinerary"
        case .booking:   "Bookings"
        case .parks:     "Parks"
        case .place:     "Places"
        case .weather:   "Weather"
        case .packing:   "Packing"
        case .todo:      "To-dos"
        case .doc:       "Documents"
        case .money:     "Money"
        case .note:      "Notes"
        case .photo:     "Photos"
        case .people:    "People"
        case .countdown: "Countdowns"
        case .date:      "Dates"
        }
    }

    /// Kind colour for text, icons and solid tiles.
    var color: Color { Color(light: hex.light, dark: hex.dark) }
    /// Kind colour at tint strength, over the card; the fill behind a `KindChip`.
    var tint: Color {
        Color(light: hex.light, dark: hex.dark, alphaLight: Self.tintPercentLight / 100, alphaDark: Self.tintPercentDark / 100)
    }
    /// Glyph on a solid tile: white on the deep light-mode hues, black on the bright dark-mode ones.
    var glyph: Color { Color(light: 0xFFFFFF, dark: 0x000000) }
}

extension Color {
    /// A colour that follows light / dark, from 0xRRGGBB values.
    init(light: UInt32, dark: UInt32, alphaLight: Double = 1, alphaDark: Double = 1) {
        func comps(_ h: UInt32) -> (Double, Double, Double) {
            (Double((h >> 16) & 0xFF) / 255, Double((h >> 8) & 0xFF) / 255, Double(h & 0xFF) / 255)
        }
        let l = comps(light), d = comps(dark)
        #if canImport(UIKit)
        self.init(uiColor: UIColor { t in
            let isDark = t.userInterfaceStyle == .dark
            let c = isDark ? d : l
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: isDark ? alphaDark : alphaLight)
        })
        #else
        self.init(nsColor: NSColor(name: nil) { a in
            let isDark = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? d : l
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: isDark ? alphaDark : alphaLight)
        })
        #endif
    }
}
