import Foundation

/// The one place that decides what a trip has spent, given typed expenses (dollars) and
/// Bread's bank links (the trip-link table, cents). Pure: no store, no network, no `Date`
/// comparisons (txn dates stay "yyyy-MM-dd" Strings and are compared as day numbers).
///
/// Rules (her decisions, 2026-12-25):
/// - An expense is covered ONLY by a `include` link carrying its `expense_id`; several are
///   summed, a nil `amount_cents` falls back to the typed amount, and the BANK amount is
///   what counts, once. An `exclude` never adds spend and never covers anything.
/// - An include whose `expense_id` is not among the loaded expenses is ignored.
/// - A bank-only include (`expense_id` nil) is added to spend, unless it looks like a typed,
///   purchased, uncovered expense (same cents, date -1...+4 days, a shared 3+ letter word, and a
///   unique pairing both ways): then it covers that expense instead (`inferred`), unless the
///   user dismissed that link on this device.
/// - nil links (not loaded / failed) never mean zero: totals fall back to typed amounts. A full
///   page of links means the rest are unknown, so bank-only spend is unknown (nil), not partial.
enum TripSpend {

    /// A bank link standing in for a typed expense.
    struct Match: Equatable {
        let linkID: UUID
        /// What the bank charged, in cents.
        let cents: Int
        /// true = found by the dedupe rule (offers "Count separately"); false = linked in Bread.
        let inferred: Bool
    }

    struct Summary {
        fileprivate let expenses: [Expense]
        fileprivate let matches: [UUID: Match]
        /// Cents of bank-only spend that counts; nil = unknown (links not loaded, or a full page).
        let bankOnlyCents: Int?

        func match(for expenseID: UUID) -> Match? { matches[expenseID] }

        func cents(of e: Expense) -> Int { matches[e.id]?.cents ?? TripSpend.cents(fromDollars: e.amount) }
        func dollars(of e: Expense) -> Double { TripSpend.dollars(fromCents: cents(of: e)) }

        var bankOnlyDollars: Double? { bankOnlyCents.map(TripSpend.dollars(fromCents:)) }
        /// Bank-only spend worth a caption (known and above zero).
        var bankOnlyShown: Double? { bankOnlyCents.flatMap { $0 > 0 ? TripSpend.dollars(fromCents: $0) : nil } }

        /// Actual spend: purchased expenses at their effective amount, plus bank-only spend.
        var spent: Double {
            TripSpend.dollars(fromCents: expenses.filter(\.isPurchased).reduce(0) { $0 + cents(of: $1) }
                              + (bankOnlyCents ?? 0))
        }
        /// Actual + not-yet-purchased spend.
        var projected: Double {
            TripSpend.dollars(fromCents: expenses.reduce(0) { $0 + cents(of: $1) } + (bankOnlyCents ?? 0))
        }

        static let bankCategory = "Bank charges"

        /// Purchased spend by category, with unmatched bank charges as their own row.
        var categoryTotals: [(category: String, total: Double)] {
            var cents: [String: Int] = [:]
            for e in expenses where e.isPurchased { cents[e.category, default: 0] += self.cents(of: e) }
            if let b = bankOnlyCents, b > 0 { cents[Self.bankCategory, default: 0] += b }
            return cents.map { (category: $0.key, total: TripSpend.dollars(fromCents: $0.value)) }
                .sorted { $0.total != $1.total ? $0.total > $1.total : $0.category < $1.category }
        }
    }

    // MARK: Conversion (the only place cents and dollars meet)

    static func dollars(fromCents cents: Int) -> Double { Double(cents) / 100 }
    static func cents(fromDollars dollars: Double) -> Int { Int((dollars * 100).rounded()) }

    // MARK: Summary

    /// - Parameters:
    ///   - links: nil = never loaded or failed.
    ///   - dismissed: link ids she chose to "Count separately" on this device.
    ///   - pageLimit: a page this long may have been cut off.
    static func summarize(expenses: [Expense], links: [TripTxnLink]?, dismissed: Set<UUID> = [],
                          pageLimit: Int = .max) -> Summary {
        guard let links else { return Summary(expenses: expenses, matches: [:], bankOnlyCents: nil) }
        let byID = Dictionary(expenses.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        // 1. Linked in Bread: include + a loaded expense_id.
        var coverCents: [UUID: Int] = [:]
        var firstLink: [UUID: UUID] = [:]
        for l in links where l.mode == .include {
            guard let eid = l.expenseID, let e = byID[eid] else { continue }
            coverCents[eid, default: 0] += l.amountCents ?? cents(fromDollars: e.amount)
            if firstLink[eid] == nil { firstLink[eid] = l.id }
        }
        var matches: [UUID: Match] = [:]
        for (eid, c) in coverCents { matches[eid] = Match(linkID: firstLink[eid]!, cents: c, inferred: false) }

        // 2. Bank-only includes, and which of them quietly cover a typed expense.
        let bankOnly = links.filter { $0.mode == .include && $0.expenseID == nil }
        let isFull = links.count >= pageLimit
        var merged: Set<UUID> = []
        if !isFull {
            let open = expenses.filter { $0.isPurchased && matches[$0.id] == nil && $0.spentOn != nil }
            var candidates: [(link: TripTxnLink, expense: Expense)] = []
            for l in bankOnly where !dismissed.contains(l.id) {
                for e in open where isCandidate(link: l, expense: e) { candidates.append((l, e)) }
            }
            var perLink: [UUID: Int] = [:], perExpense: [UUID: Int] = [:]
            for p in candidates { perLink[p.link.id, default: 0] += 1; perExpense[p.expense.id, default: 0] += 1 }
            for p in candidates where perLink[p.link.id] == 1 && perExpense[p.expense.id] == 1 {
                matches[p.expense.id] = Match(linkID: p.link.id, cents: p.link.amountCents ?? 0, inferred: true)
                merged.insert(p.link.id)
            }
        }
        let bankOnlyCents: Int? = isFull ? nil
            : bankOnly.filter { !merged.contains($0.id) }.reduce(0) { $0 + ($1.amountCents ?? 0) }
        return Summary(expenses: expenses, matches: matches, bankOnlyCents: bankOnlyCents)
    }

    // MARK: Dedupe

    static func isCandidate(link: TripTxnLink, expense: Expense) -> Bool {
        guard let c = link.amountCents, c == cents(fromDollars: expense.amount),
              let spent = expense.spentOn, let spentDay = dayNumber(dateOnlyString(from: spent)),
              let txnDay = link.txnDate.flatMap(dayNumber) else { return false }
        let delta = txnDay - spentDay
        guard delta >= -1, delta <= 4 else { return false }
        return !words(link.merchant).isDisjoint(with: words(expense.description))
    }

    /// Lowercased runs of 3+ letters.
    static func words(_ text: String?) -> Set<String> {
        guard let text else { return [] }
        let parts = text.lowercased().components(separatedBy: CharacterSet.letters.inverted)
        return Set(parts.filter { $0.count >= 3 })
    }

    /// Days since 1970-01-01 of a "yyyy-MM-dd" string (proleptic Gregorian); nil if malformed.
    static func dayNumber(_ s: String) -> Int? {
        let p = s.prefix(10).split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 3, p[0].count == 4, p[1].count == 2, p[2].count == 2,
              let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        let yy = m <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }
}

/// "Count separately": a device-local dismissal of an inferred bank match. Never a DB write.
/// Stored per account so another sign-in on this device does not inherit it.
enum BankMatchDismissals {
    static func key(account: String) -> String { "horizon.bankMatchDismissed.\(account)" }

    static func load(account: String, defaults: UserDefaults = .standard) -> Set<UUID> {
        Set((defaults.stringArray(forKey: key(account: account)) ?? []).compactMap(UUID.init(uuidString:)))
    }

    static func add(_ linkID: UUID, account: String, defaults: UserDefaults = .standard) {
        var all = load(account: account, defaults: defaults)
        all.insert(linkID)
        defaults.set(all.map(\.uuidString).sorted(), forKey: key(account: account))
    }
}
