import Foundation

/// What the quick-add bar can create (redesign Q1/Q2). Pure: no SwiftUI, no stores, so the routing
/// is unit-tested (`QuickAddRouterTests`).
enum QuickAddKind: String, CaseIterable, Identifiable, Hashable {
    case activity, meal, booking, packing, todo, expense, note, link, photo, file

    var id: String { rawValue }

    var label: String {
        switch self {
        case .activity: "Activity"
        case .meal:     "Meal"
        case .booking:  "Booking"
        case .packing:  "Packing item"
        case .todo:     "To-do"
        case .expense:  "Expense"
        case .note:     "Note"
        case .link:     "Link"
        case .photo:    "Photo"
        case .file:     "File"
        }
    }

    var systemImage: String {
        switch self {
        case .activity: "figure.walk"
        case .meal:     "fork.knife"
        case .booking:  "ticket"
        case .packing:  "suitcase"
        case .todo:     "checkmark.circle"
        case .expense:  "dollarsign.circle"
        case .note:     "note.text"
        case .link:     "link"
        case .photo:    "photo"
        case .file:     "doc"
        }
    }

    /// Created straight away from the typed text (with Undo where it can be undone); the rest
    /// open an existing editor or screen.
    var addsAtOnce: Bool { self == .packing || self == .todo || self == .link }

    /// The tab where the new thing shows up (nil = stay where she is).
    var landingTab: TripPageTab? {
        switch self {
        case .packing, .todo: .pack
        case .link, .file, .note: .files
        case .activity, .meal, .booking, .expense, .photo: nil
        }
    }
}

/// The decision for one piece of typed text.
struct QuickAddRoute: Equatable {
    var kind: QuickAddKind
    /// The title to create with, with any routing prefix or amount removed. May be empty only for
    /// `.note` (it opens the notes and writes nothing).
    var title: String
    /// A "$12.50" typed in the text, in dollars.
    var amount: Double?
}

enum QuickAddRouter {
    /// Prefixes that force a kind ("pack: sunscreen"). Checked first, case-insensitively.
    static let prefixes: [(String, QuickAddKind)] = [
        ("note:", .note), ("pack:", .packing), ("packing:", .packing), ("todo:", .todo), ("to-do:", .todo),
        ("booking:", .booking), ("book:", .booking), ("expense:", .expense), ("spend:", .expense),
        ("activity:", .activity),
    ]

    /// Words that make a pack-tab entry a task, not something to put in the suitcase.
    static let taskVerbs: Set<String> = [
        "book", "buy", "call", "pay", "print", "renew", "check", "confirm", "charge", "email", "order",
        "reserve", "arrange", "get", "make", "schedule", "ask", "cancel", "download", "exchange", "find",
        "send", "set", "update", "text", "pick", "drop", "notify", "hold", "apply", "pre-order", "register",
    ]

    /// Words that read as a booking confirmation.
    static let bookingWords: [String] = [
        "confirmation", "hotel", "flight", "reservation", "airbnb", "rental car", "check-in", "boarding pass",
    ]

    /// Nil for empty (or whitespace-only) text. `isTravel` is false for a party or dinner (no packing).
    static func route(_ raw: String, tab: TripPageTab, isTravel: Bool) -> QuickAddRoute? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()

        for (prefix, kind) in prefixes where lower.hasPrefix(prefix) {
            let rest = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if kind == .note { return QuickAddRoute(kind: .note, title: rest) }
            guard !rest.isEmpty else { return nil }
            return routeForced(kind, rest)
        }

        if isLink(text) { return QuickAddRoute(kind: .link, title: text) }

        let (amount, stripped) = amountAndTitle(text)
        if let amount {
            return QuickAddRoute(kind: .expense, title: stripped.isEmpty ? "Expense" : stripped, amount: amount)
        }
        // Money tab: whatever she types is spending, with or without a $ sign.
        if tab == .money { return QuickAddRoute(kind: .expense, title: text) }

        switch tab {
        case .itinerary:
            if mealPrefix(lower) { return QuickAddRoute(kind: .meal, title: text) }
            if looksLikeBooking(lower) { return QuickAddRoute(kind: .booking, title: text) }
            return QuickAddRoute(kind: .activity, title: text)
        case .pack:
            let first = lower.split(whereSeparator: { !$0.isLetter && $0 != "-" }).first.map(String.init) ?? ""
            if !isTravel || taskVerbs.contains(first) { return QuickAddRoute(kind: .todo, title: text) }
            return QuickAddRoute(kind: .packing, title: text)
        case .files:
            // Notes and files: typing there is a note; a link was caught above.
            return QuickAddRoute(kind: .note, title: text)
        case .overview, .money:
            if looksLikeBooking(lower) { return QuickAddRoute(kind: .booking, title: text) }
            return QuickAddRoute(kind: .todo, title: text)
        }
    }

    /// A kind picked from the "+" menu with text already typed: the text becomes that kind's title.
    /// Nil when there is nothing to carry (the menu then just opens the editor blank).
    static func routeForced(_ kind: QuickAddKind, _ raw: String) -> QuickAddRoute? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if kind == .expense {
            let (amount, stripped) = amountAndTitle(text)
            return QuickAddRoute(kind: .expense, title: stripped.isEmpty ? (amount == nil ? text : "Expense") : stripped,
                                 amount: amount)
        }
        return QuickAddRoute(kind: kind, title: text)
    }

    static func isLink(_ text: String) -> Bool {
        let t = text.lowercased()
        guard !t.contains(" ") else { return false }
        return t.hasPrefix("http://") || t.hasPrefix("https://") || t.hasPrefix("www.")
    }

    private static func mealPrefix(_ lower: String) -> Bool {
        ["breakfast:", "lunch:", "dinner:"].contains { lower.hasPrefix($0) }
    }

    private static func looksLikeBooking(_ lower: String) -> Bool {
        bookingWords.contains { lower.contains($0) }
    }

    /// "$12.50", "$ 12" or "$1,250.50" anywhere in the text. Returns the amount and the text without it.
    /// A comma followed by exactly three digits is a thousands separator ("$1,250" is 1250); a comma
    /// followed by one or two is a decimal one ("$12,5" is 12.5).
    static func amountAndTitle(_ text: String) -> (Double?, String) {
        let pattern = #"\$\s?(?:\d{1,3}(?:,\d{3})+(?:\.\d{1,2})?|\d+(?:[.,]\d{1,2})?)"#
        guard let range = text.range(of: pattern, options: .regularExpression) else {
            return (nil, text)
        }
        var digits = String(text[range].dropFirst().filter { !$0.isWhitespace })
        if digits.range(of: #"^\d{1,3}(,\d{3})+(\.\d{1,2})?$"#, options: .regularExpression) != nil {
            digits = digits.replacingOccurrences(of: ",", with: "")
        } else {
            digits = digits.replacingOccurrences(of: ",", with: ".")
        }
        var rest = text
        rest.removeSubrange(range)
        let cleaned = rest.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return (Double(digits), cleaned)
    }

    /// The hint under the field: what Add will do with this text.
    static func hint(for route: QuickAddRoute) -> String {
        switch route.kind {
        case .packing: "Adds a packing item"
        case .todo:    "Adds a to-do"
        case .expense: "Opens a new expense"
        case .booking: "Opens a new booking"
        case .activity: "Opens a new activity"
        case .meal:    "Opens a new meal"
        case .note:    "Opens your notes"
        case .link:    "Adds a link"
        case .photo, .file: "Opens Notes and files"
        }
    }
}
