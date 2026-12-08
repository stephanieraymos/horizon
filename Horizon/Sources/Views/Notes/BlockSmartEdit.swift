import Foundation

/// The block edits `ContentBlockRow.smart` makes (Return splits, markdown
/// shortcuts, slash-menu conversion), kept pure so they can be tested. Every
/// one keeps the block's runs — and their `extra` (Carousel links, strike,
/// code, bg, wiki) — by slicing them, never by rebuilding the block from its
/// plain text, which wrote formatting-free runs back over Carousel's.
/// Offsets are UTF-16, the unit UITextView / NSTextView use.
enum BlockSmartEdit {
    /// Block types whose content is the rich-text runs.
    static func holdsRichText(_ type: ContentBlockType) -> Bool {
        switch type {
        case .text, .heading, .todo, .bullet, .numbered, .code: true
        default: false
        }
    }

    /// The offset of a newline the user just typed or pasted, comparing the
    /// text before and after the edit; nil when the edit added none. A newline
    /// that was already in the block (Carousel keeps them inside a paragraph)
    /// never counts, so typing elsewhere doesn't split the block there.
    static func typedNewlineOffset(old: String, new: String) -> Int? {
        let o = Array(old.utf16), n = Array(new.utf16)
        var p = 0
        while p < o.count, p < n.count, o[p] == n[p] { p += 1 }
        var s = 0
        while s < o.count - p, s < n.count - p, o[o.count - 1 - s] == n[n.count - 1 - s] { s += 1 }
        return n[p ..< n.count - s].firstIndex(of: 0x0A)   // ArraySlice: index into `n`
    }

    /// What Return does at `offset` (the newline's position in `runs`).
    enum ReturnResult: Equatable {
        /// Text before the newline stays in `block`; text after goes to `inserted`.
        case split(block: ContentBlock, inserted: ContentBlock)
        /// Return on an empty list item ends the list (the item becomes text).
        case exitList(ContentBlock)
    }

    static func pressReturn(_ block: ContentBlock, runs: [RichRun], at offset: Int) -> ReturnResult {
        let head = runs.split(atUTF16: offset).head
        let tail = runs.split(atUTF16: offset + 1).tail   // drops the newline itself
        let isListy = block.type == .bullet || block.type == .numbered || block.type == .todo
        var b = block
        if isListy && head.isEmpty && tail.isEmpty {
            b.type = .text
            setRuns([], on: &b)
            return .exitList(b)
        }
        setRuns(head, on: &b)
        var nb = ContentBlock(type: isListy ? block.type : .text)
        if nb.type == .todo { nb.checked = false }
        setRuns(tail, on: &nb)
        return .split(block: b, inserted: nb)
    }

    /// A markdown shortcut at the start of a text block: the block type and
    /// how many characters (all ASCII, so also UTF-16 units) the marker takes.
    static func markdownShortcut(_ s: String) -> (type: ContentBlockType, strip: Int)? {
        if s.hasPrefix("### ")        { return (.heading, 4) }
        if s.hasPrefix("## ")         { return (.heading, 3) }
        if s.hasPrefix("# ")          { return (.heading, 2) }
        if s.hasPrefix("- [ ] ")      { return (.todo, 6) }
        if s.hasPrefix("[ ] ")        { return (.todo, 4) }
        if s.hasPrefix("[] ")         { return (.todo, 3) }
        if s.hasPrefix("- ")          { return (.bullet, 2) }
        if s.hasPrefix("* ")          { return (.bullet, 2) }
        if s.hasPrefix("```")         { return (.code, 3) }
        if let n = numberedPrefix(s)  { return (.numbered, n) }
        return nil
    }

    /// The shortcut to apply after an edit, or nil. Only when the edit
    /// completed it: a block that already started with that marker (text from
    /// Carousel or an older Horizon) isn't converted by typing elsewhere in it.
    static func newShortcut(old: String, new: String) -> (type: ContentBlockType, strip: Int)? {
        guard let s = markdownShortcut(new) else { return nil }
        if let before = markdownShortcut(old), before == s { return nil }
        return s
    }

    /// The block turned into `type`, minus the marker's first `strip` characters.
    static func applyingShortcut(_ block: ContentBlock, runs: [RichRun],
                                 type: ContentBlockType, strip: Int) -> ContentBlock {
        var b = block
        b.type = type
        if type == .todo { b.checked = false }
        setRuns(runs.droppingUTF16Prefix(strip), on: &b)
        return b
    }

    /// The slash-menu conversion: the "/command" typed at the start (and one
    /// space after it) is removed; the rest of the text and its runs stay when
    /// the new type holds rich text.
    static func converted(_ block: ContentBlock, runs: [RichRun], to type: ContentBlockType) -> ContentBlock {
        var b = block
        b.type = type
        if type == .todo { b.checked = false }
        guard holdsRichText(type) else {
            b.text = nil
            b.runs = nil
            return b
        }
        setRuns(runs.droppingUTF16Prefix(slashCommandLength(runs.plainText)), on: &b)
        return b
    }

    /// UTF-16 length of a leading "/command" plus one following space.
    static func slashCommandLength(_ s: String) -> Int {
        guard s.hasPrefix("/") else { return 0 }
        let u = Array(s.utf16)
        var i = 0
        while i < u.count, u[i] != 0x20, u[i] != 0x0A { i += 1 }
        if i < u.count, u[i] == 0x20 { i += 1 }
        return i
    }

    /// Length of a leading "N. " numbered-list marker, or nil if absent.
    static func numberedPrefix(_ s: String) -> Int? {
        guard let dot = s.firstIndex(of: ".") else { return nil }
        let digits = s[s.startIndex..<dot]
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
        let after = s.index(after: dot)
        guard after < s.endIndex, s[after] == " " else { return nil }
        return s.utf16.distance(from: s.startIndex, to: after) + 1
    }

    /// Stores runs and the plain `text` mirror the same way the editor's binding does.
    static func setRuns(_ runs: [RichRun], on block: inout ContentBlock) {
        block.runs = runs.isEmpty ? nil : runs
        // Runs Horizon couldn't decode ride in `extra["runs"]` and are written
        // back while the block is untouched. Once she edits it they are stale:
        // left in place they would be saved beside the new text.
        block.extra["runs"] = nil
        let plain = runs.plainText
        block.text = plain.isEmpty ? nil : plain
    }

    /// What the rich-text editor shows for a block: its runs, or its plain text
    /// as one run when it has none.
    static func editorRuns(_ block: ContentBlock) -> [RichRun] {
        if let r = block.runs, !r.isEmpty { return r }
        let t = block.text ?? ""
        return t.isEmpty ? [] : [RichRun(text: t)]
    }

    /// A plain-text edit (the timeline and caption TextFields). Text is what
    /// those fields show, so runs that no longer match it are dropped; left in
    /// place they came back as the block's content after "Turn Into" text,
    /// without what she typed (horizon#13).
    static func setPlainText(_ text: String, on block: inout ContentBlock) {
        block.text = text
        if let runs = block.runs, runs.plainText != text { block.runs = nil }
        block.extra["runs"] = nil   // undecodable runs: stale once the text changes
    }

    /// The block with `text` and `runs` agreeing, whichever the editor treats as
    /// the content (horizon#13). Rich-text types show their runs, so the text
    /// mirror is rebuilt from them; other types are edited as plain text, so
    /// runs that disagree are dropped. Carousel's unsupported blocks are untouched.
    static func reconciled(_ block: ContentBlock) -> ContentBlock {
        var b = block
        guard b.type != .unsupported else { return b }
        if holdsRichText(b.type) {
            if let runs = b.runs { if runs.isEmpty { b.runs = nil } else { setRuns(runs, on: &b) } }
        } else if let runs = b.runs, runs.plainText != (b.text ?? "") {
            b.runs = nil
        }
        return b
    }
}
