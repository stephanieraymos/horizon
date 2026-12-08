import SwiftUI
#if os(iOS)
import UIKit
typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
#else
import AppKit
typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
#endif

/// One styled run of text inside a block. Stored as JSON on the block so inline
/// bold/italic/color survives the jsonb round-trip and renders the same on both
/// platforms. The block's plain `text` stays as a mirror for search/preview.
struct RichRun: Codable, Hashable {
    var text: String
    var bold: Bool?
    var italic: Bool?
    var color: String?   // hex
    /// Run attributes Horizon doesn't model (RichBlocks' code, strike, underline,
    /// bg, link, wiki …), kept so an untouched block round-trips unchanged.
    var extra: [String: JSONValue] = [:]

    init(text: String, bold: Bool? = nil, italic: Bool? = nil, color: String? = nil) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.color = color
    }

    private enum CodingKeys: String, CodingKey { case text, bold, italic, color }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let all = try decoder.container(keyedBy: AnyCodingKey.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        bold = try c.decodeIfPresent(Bool.self, forKey: .bold)
        italic = try c.decodeIfPresent(Bool.self, forKey: .italic)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        for key in all.allKeys where CodingKeys(rawValue: key.stringValue) == nil {
            extra[key.stringValue] = try all.decode(JSONValue.self, forKey: key)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyCodingKey.self)
        try c.encode(text, forKey: AnyCodingKey("text"))
        try c.encodeIfPresent(bold, forKey: AnyCodingKey("bold"))
        try c.encodeIfPresent(italic, forKey: AnyCodingKey("italic"))
        try c.encodeIfPresent(color, forKey: AnyCodingKey("color"))
        for (k, v) in extra where CodingKeys(rawValue: k) == nil {
            try c.encode(v, forKey: AnyCodingKey(k))
        }
    }
}

extension Array where Element == RichRun {
    /// The plain concatenation, for the `text` mirror and previews.
    var plainText: String { map(\.text).joined() }

    /// Collapses adjacent runs that share styling, so the model stays compact.
    func coalesced() -> [RichRun] {
        var out: [RichRun] = []
        for run in self where !run.text.isEmpty {
            if var last = out.last,
               last.bold == run.bold, last.italic == run.italic, last.color == run.color,
               last.extra == run.extra {
                last.text += run.text
                out[out.count - 1] = last
            } else {
                out.append(run)
            }
        }
        return out
    }

    /// Splits the runs at a UTF-16 offset into their plain text (the unit
    /// UITextView / NSTextView ranges use). Each half keeps its runs' styling
    /// and `extra` (Carousel links, strike, code …); a run straddling the cut
    /// becomes two runs with the same attributes. Empty runs are dropped.
    func split(atUTF16 offset: Int) -> (head: [RichRun], tail: [RichRun]) {
        var head: [RichRun] = [], tail: [RichRun] = []
        var pos = 0
        for run in self {
            let len = run.text.utf16.count
            if pos + len <= offset {
                head.append(run)
            } else if pos >= offset {
                tail.append(run)
            } else {
                let u = run.text.utf16
                let cut = u.index(u.startIndex, offsetBy: offset - pos)
                var a = run, b = run
                a.text = String(run.text[..<cut])
                b.text = String(run.text[cut...])
                head.append(a); tail.append(b)
            }
            pos += len
        }
        return (head.filter { !$0.text.isEmpty }, tail.filter { !$0.text.isEmpty })
    }

    /// The runs without their first `count` UTF-16 units (a markdown marker or
    /// slash command typed at the start of the block).
    func droppingUTF16Prefix(_ count: Int) -> [RichRun] {
        split(atUTF16: count).tail
    }
}

extension NSAttributedString.Key {
    /// Carries a run's `RichRun.extra` through the editor's text storage.
    static let horizonRunExtra = NSAttributedString.Key("HorizonRunExtra")
}

/// The value stored under `.horizonRunExtra`: the extras as canonical JSON
/// (sorted keys). A plain string, so Copy and drag can archive the attributed
/// string (`NSKeyedArchiver` can't encode an arbitrary NSObject — Copy failed
/// on such a run), and equal extras give equal strings, so neighbouring
/// characters with the same extras stay one run.
enum RunExtraAttribute {
    static func value(for extra: [String: JSONValue]) -> String? {
        guard !extra.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(extra) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Nil for a missing or malformed value (e.g. pasted from elsewhere).
    static func extra(from value: Any?) -> [String: JSONValue]? {
        guard let string = value as? String,
              let extra = try? JSONDecoder().decode([String: JSONValue].self, from: Data(string.utf8)),
              !extra.isEmpty else { return nil }
        return extra
    }

    /// Typing attributes without the extras: a new word typed after a link or
    /// strike run must not join it. Existing characters keep theirs.
    static func stripped(_ attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var attrs = attrs
        attrs[.horizonRunExtra] = nil
        return attrs
    }

    /// True when the caret sits strictly inside one run's extras: the
    /// characters on both sides carry the same value. Typing there belongs to
    /// that run (a word added mid-link stays in the link); at either edge it
    /// does not.
    static func isInsideRun(_ attr: NSAttributedString, selection: NSRange) -> Bool {
        let caret = selection.location
        guard selection.length == 0, caret > 0, caret < attr.length,
              let before = attr.attribute(.horizonRunExtra, at: caret - 1, effectiveRange: nil) as? String,
              let after = attr.attribute(.horizonRunExtra, at: caret, effectiveRange: nil) as? String
        else { return false }
        return before == after
    }
}

/// Converts between our `[RichRun]` model and `NSAttributedString` for the
/// UITextView / NSTextView editor.
enum RichTextConverter {
    /// Builds an attributed string, applying each run's bold/italic/color over
    /// the given base font and color.
    static func attributed(_ runs: [RichRun], baseFont: PlatformFont,
                           baseColor: PlatformColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let source = runs.isEmpty ? [RichRun(text: "")] : runs
        for run in source {
            var font = baseFont
            if run.bold == true { font = font.withBold() }
            if run.italic == true { font = font.withItalic() }
            var attrs: [NSAttributedString.Key: Any] = [.font: font]
            if let hex = run.color, let c = Color(hex: hex) {
                attrs[.foregroundColor] = PlatformColor(c)
            } else {
                attrs[.foregroundColor] = baseColor
            }
            // Unmodelled run attributes (link, strike …) ride on the characters,
            // so they survive edits to the text around them.
            if let extra = RunExtraAttribute.value(for: run.extra) { attrs[.horizonRunExtra] = extra }
            result.append(NSAttributedString(string: run.text, attributes: attrs))
        }
        return result
    }

    /// Reads styling back out of an attributed string into runs. `baseColor` is
    /// the editor's default text color; runs matching it record `color = nil` so
    /// default text stays adaptive (light/dark) instead of baking the resolved
    /// label color (e.g. white in dark mode) in as an explicit hex — which then
    /// reads as "no style" / invisible and makes styled words look like they
    /// reverted when a note is reopened.
    static func runs(from attr: NSAttributedString, baseColor: PlatformColor? = nil) -> [RichRun] {
        var out: [RichRun] = []
        let full = NSRange(location: 0, length: attr.length)
        let baseHex = baseColor.map(hexString(of:))
        attr.enumerateAttributes(in: full) { attrs, range, _ in
            let text = (attr.string as NSString).substring(with: range)
            guard !text.isEmpty else { return }
            var bold: Bool? = nil
            var italic: Bool? = nil
            if let font = attrs[.font] as? PlatformFont {
                let traits = font.fontDescriptor.symbolicTraits
                #if os(iOS)
                if traits.contains(.traitBold)   { bold = true }
                if traits.contains(.traitItalic) { italic = true }
                #else
                if traits.contains(.bold)   { bold = true }
                if traits.contains(.italic) { italic = true }
                #endif
            }
            var color: String? = nil
            if let pc = attrs[.foregroundColor] as? PlatformColor {
                let hex = hexString(of: pc)
                if hex != baseHex { color = hex }
            }
            var run = RichRun(text: text, bold: bold, italic: italic, color: color)
            if let extra = RunExtraAttribute.extra(from: attrs[.horizonRunExtra]) { run.extra = extra }
            out.append(run)
        }
        return out.coalesced()
    }

    /// Hex for a platform color, resolved through SwiftUI so both platforms use
    /// the same representation.
    private static func hexString(of pc: PlatformColor) -> String {
        #if os(iOS)
        return Color(uiColor: pc).toHexString()
        #else
        return Color(nsColor: pc).toHexString()
        #endif
    }
}

extension PlatformFont {
    func withBold() -> PlatformFont {
        #if os(iOS)
        return addingTrait(.traitBold)
        #else
        return addingTrait(.bold)
        #endif
    }
    func withItalic() -> PlatformFont {
        #if os(iOS)
        return addingTrait(.traitItalic)
        #else
        return addingTrait(.italic)
        #endif
    }

    #if os(iOS)
    private func addingTrait(_ trait: UIFontDescriptor.SymbolicTraits) -> PlatformFont {
        let combined = fontDescriptor.symbolicTraits.union(trait)
        guard let desc = fontDescriptor.withSymbolicTraits(combined) else { return self }
        return PlatformFont(descriptor: desc, size: pointSize)
    }
    #else
    private func addingTrait(_ trait: NSFontDescriptor.SymbolicTraits) -> PlatformFont {
        let combined = fontDescriptor.symbolicTraits.union(trait)
        let desc = fontDescriptor.withSymbolicTraits(combined)
        return PlatformFont(descriptor: desc, size: pointSize) ?? self
    }
    #endif
}
