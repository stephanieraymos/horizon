import XCTest
@testable import Horizon

/// TripSpend: each purchase counted once using Bread's bank links (2026-12-25 decisions).
final class TripSpendTests: XCTestCase {
    private let trip = UUID()

    private func expense(_ amount: Double, _ title: String = "Dinner", status: PurchaseStatus = .purchased,
                          on day: String? = "2026-12-10", category: String = "Food") -> Expense {
        Expense(tripID: trip, category: category, description: title, amount: amount,
                spentOn: day.flatMap(dateOnly(from:)), status: status)
    }

    private func link(_ cents: Int?, mode: TripTxnLink.Mode? = .include, expense: Expense? = nil,
                      date: String? = "2026-12-10", merchant: String? = nil, txn: UUID = UUID()) -> TripTxnLink {
        TripTxnLink(tripID: trip, bankTxnID: txn, mode: mode, expenseID: expense?.id, cents: cents,
                    txnDate: date, merchant: merchant)
    }

    private func spent(_ e: [Expense], _ l: [TripTxnLink]?, dismissed: Set<UUID> = [],
                       limit: Int = .max) -> Double {
        TripSpend.summarize(expenses: e, links: l, dismissed: dismissed, pageLimit: limit).spent
    }

    func testCentsToDollarsOnce() {
        XCTAssertEqual(TripSpend.dollars(fromCents: 5240), 52.40, accuracy: 0.0001)
        XCTAssertEqual(TripSpend.cents(fromDollars: 52.40), 5240)
        XCTAssertEqual(TripSpend.cents(fromDollars: 0.29), 29, "no 28.999 truncation")
    }

    func test5240CentsCoversFiftyDollarExpenseAsFiftyTwoForty() {
        let e = expense(50)
        XCTAssertEqual(spent([e], [link(5240, expense: e)]), 52.40, accuracy: 0.0001)
    }

    func testNilLinksFallBackToTypedButEmptyIsLoaded() {
        let e = expense(50)
        let nilSummary = TripSpend.summarize(expenses: [e], links: nil)
        XCTAssertEqual(nilSummary.spent, 50)
        XCTAssertNil(nilSummary.bankOnlyCents, "not loaded is unknown, not zero")
        let empty = TripSpend.summarize(expenses: [e], links: [])
        XCTAssertEqual(empty.spent, 50)
        XCTAssertEqual(empty.bankOnlyCents, 0, "loaded and empty is a known zero")
    }

    func testBankOnlyIncludeIsAdded() {
        let e = expense(30)
        let s = TripSpend.summarize(expenses: [e], links: [link(1500, merchant: "Shell")])
        XCTAssertEqual(s.spent, 45, accuracy: 0.0001)
        XCTAssertEqual(s.bankOnlyShown ?? 0, 15, accuracy: 0.0001)
    }

    func testSeveralIncludesOnOneExpenseAreSummed() {
        let e = expense(50)
        XCTAssertEqual(spent([e], [link(3000, expense: e), link(2240, expense: e)]), 52.40, accuracy: 0.0001)
    }

    func testIncludeWithNilAmountFallsBackToTyped() {
        let e = expense(50)
        XCTAssertEqual(spent([e], [link(nil, expense: e)]), 50)
    }

    func testExcludeNeverAddsSpend() {
        let e = expense(20)
        XCTAssertEqual(spent([e], [link(9999, mode: .exclude)]), 20)
    }

    func testExcludeWithExpenseIDLeavesTypedExpenseCounted() {
        let e = expense(20)
        XCTAssertEqual(spent([e], [link(2500, mode: .exclude, expense: e)]), 20)
    }

    func testUnknownModeIsIgnored() {
        let e = expense(20)
        XCTAssertEqual(spent([e], [link(7777, mode: nil), link(7777, mode: nil, expense: e)]), 20)
    }

    func testIncludeForUnloadedExpenseIsIgnoredNotBankOnly() {
        let e = expense(20)
        let gone = expense(99)
        XCTAssertEqual(spent([e], [link(4000, expense: gone)]), 20)
    }

    func testIncludeOnNotPurchasedExpenseDoesNotEnterSpent() {
        let e = expense(40, status: .notPurchased)
        let s = TripSpend.summarize(expenses: [e], links: [link(4100, expense: e)])
        XCTAssertEqual(s.spent, 0)
        XCTAssertEqual(s.projected, 41, accuracy: 0.0001)
    }

    func testFullPageMarksBankOnlyUnknown() {
        let e = expense(50)
        let links = [link(1500), link(1600)]
        let s = TripSpend.summarize(expenses: [e], links: links, pageLimit: 2)
        XCTAssertNil(s.bankOnlyCents)
        XCTAssertEqual(s.spent, 50, "unknown bank-only is not added, never guessed")
        let notFull = TripSpend.summarize(expenses: [e], links: links, pageLimit: 3)
        XCTAssertEqual(notFull.bankOnlyCents, 3100)
    }

    func testFullPageStillAppliesLinksToExpenses() {
        let e = expense(50)
        let s = TripSpend.summarize(expenses: [e], links: [link(5240, expense: e), link(1)], pageLimit: 2)
        XCTAssertEqual(s.spent, 52.40, accuracy: 0.0001)
    }

    func testDuplicateBankChargesAreEachCounted() {
        XCTAssertEqual(spent([], [link(1500, merchant: "Shell"), link(1500, merchant: "Shell")]), 30, accuracy: 0.0001)
    }

    // MARK: dedupe

    func testDedupeFoldsBankChargeIntoItsExpense() {
        let e = expense(12, "Blue Bottle coffee")
        let l = link(1200, date: "2026-12-11", merchant: "BLUE BOTTLE COFFEE #12")
        let s = TripSpend.summarize(expenses: [e], links: [l])
        XCTAssertEqual(s.spent, 12, accuracy: 0.0001, "counted once, not 24")
        XCTAssertEqual(s.bankOnlyCents, 0)
        XCTAssertEqual(s.match(for: e.id), TripSpend.Match(linkID: l.id, cents: 1200, inferred: true))
    }

    func testDedupeDateWindowIsMinusOneToPlusFour() {
        let e = expense(12, "Blue Bottle coffee")
        for (day, merged) in [("2026-12-09", true), ("2026-12-14", true), ("2026-12-08", false), ("2026-12-15", false)] {
            let s = TripSpend.summarize(expenses: [e], links: [link(1200, date: day, merchant: "Blue Bottle")])
            XCTAssertEqual(s.match(for: e.id) != nil, merged, day)
        }
    }

    func testDedupeNeedsSameCentsAndSharedWord() {
        let e = expense(12, "Blue Bottle coffee")
        XCTAssertNil(TripSpend.summarize(expenses: [e], links: [link(1201, merchant: "Blue Bottle")]).match(for: e.id))
        XCTAssertNil(TripSpend.summarize(expenses: [e], links: [link(1200, merchant: "Shell Gas")]).match(for: e.id))
        XCTAssertNil(TripSpend.summarize(expenses: [e], links: [link(1200, merchant: "AB Co")]).match(for: e.id),
                     "words under 3 letters never match")
    }

    func testDedupeSkipsNotPurchasedAndAlreadyCoveredExpenses() {
        let todo = expense(12, "Blue Bottle coffee", status: .notPurchased)
        XCTAssertNil(TripSpend.summarize(expenses: [todo], links: [link(1200, merchant: "Blue Bottle")]).match(for: todo.id))
        let e = expense(12, "Blue Bottle coffee")
        let covered = TripSpend.summarize(expenses: [e],
                                          links: [link(1200, expense: e), link(1200, merchant: "Blue Bottle")])
        XCTAssertFalse(covered.match(for: e.id)!.inferred)
        XCTAssertEqual(covered.spent, 24, accuracy: 0.0001, "an already linked expense does not also absorb another charge")
    }

    func testAmbiguousPairingsAreNotMerged() {
        let a = expense(12, "Blue Bottle coffee")
        let b = expense(12, "Blue Bottle latte")
        let one = TripSpend.summarize(expenses: [a, b], links: [link(1200, merchant: "Blue Bottle")])
        XCTAssertNil(one.match(for: a.id)); XCTAssertNil(one.match(for: b.id))
        XCTAssertEqual(one.spent, 36, accuracy: 0.0001)
        let two = TripSpend.summarize(expenses: [a], links: [link(1200, merchant: "Blue Bottle"), link(1200, merchant: "Blue Bottle 2")])
        XCTAssertNil(two.match(for: a.id), "two candidate charges for one expense")
        XCTAssertEqual(two.spent, 36, accuracy: 0.0001)
    }

    func testDismissedPairIsNeverReMerged() {
        let e = expense(12, "Blue Bottle coffee")
        let l = link(1200, merchant: "Blue Bottle")
        let s = TripSpend.summarize(expenses: [e], links: [l], dismissed: [l.id])
        XCTAssertNil(s.match(for: e.id))
        XCTAssertEqual(s.spent, 24, accuracy: 0.0001)
    }

    func testDedupeOffOnFullPage() {
        let e = expense(12, "Blue Bottle coffee")
        let s = TripSpend.summarize(expenses: [e], links: [link(1200, merchant: "Blue Bottle")], pageLimit: 1)
        XCTAssertNil(s.match(for: e.id))
    }

    func testCategoryTotalsUseEffectiveAmountsAndBankRow() {
        let e = expense(50, category: "Food")
        let s = TripSpend.summarize(expenses: [e], links: [link(5240, expense: e), link(1500, merchant: "Shell")])
        XCTAssertEqual(s.categoryTotals.map(\.category), ["Food", TripSpend.Summary.bankCategory])
        XCTAssertEqual(s.categoryTotals[0].total, 52.40, accuracy: 0.0001)
    }

    func testStopwordsAndPurchasedFromInWordTest() {
        let tip = expense(20, "Tip for the guide", on: "2026-12-10")
        let parking = link(2000, date: "2026-12-11", merchant: "THE PARKING SPOT")
        let s = TripSpend.summarize(expenses: [tip], links: [parking])
        XCTAssertNil(s.match(for: tip.id), "'the' and 'for' are stopwords")
        XCTAssertEqual(s.spent, 40, accuracy: 0.0001)
        var shop = expense(12, "Groceries")
        shop.purchasedFrom = "Safeway"
        XCTAssertNotNil(TripSpend.summarize(expenses: [shop], links: [link(1200, merchant: "SAFEWAY #44")]).match(for: shop.id),
                        "the store she logged counts as a word")
    }

    func testBreadDismissalIsNeverReMerged() {
        let a = expense(12, "Blue Bottle coffee")
        let l = link(1200, merchant: "Blue Bottle")
        let pair = TripSpend.Pair(expense: a.id, txn: l.bankTxnID!)
        let s = TripSpend.summarize(expenses: [a], links: [l], dismissedPairs: [pair])
        XCTAssertNil(s.match(for: a.id))
        XCTAssertEqual(s.spent, 24, accuracy: 0.0001)
    }

    func testDismissalCountsTowardAmbiguityAndWordlessRivalBlocksMerge() {
        let a = expense(12, "Blue Bottle coffee")
        let b = expense(12, "Snacks")
        let l = link(1200, merchant: "Blue Bottle")
        let pair = TripSpend.Pair(expense: a.id, txn: l.bankTxnID!)
        let s = TripSpend.summarize(expenses: [a, b], links: [l], dismissedPairs: [pair])
        XCTAssertNil(s.match(for: a.id)); XCTAssertNil(s.match(for: b.id))
        XCTAssertEqual(s.spent, 36, accuracy: 0.0001)
        // The dismissal is on the OTHER expense; the rival still makes the charge ambiguous.
        let t = TripSpend.summarize(expenses: [a, b], links: [l],
                                    dismissedPairs: [TripSpend.Pair(expense: b.id, txn: l.bankTxnID!)])
        XCTAssertNil(t.match(for: a.id))
    }

    func testUnknownBreadDismissalsInferNothing() {
        let a = expense(12, "Blue Bottle coffee")
        let s = TripSpend.summarize(expenses: [a], links: [link(1200, merchant: "Blue Bottle")], dismissedPairs: nil)
        XCTAssertNil(s.match(for: a.id))
        XCTAssertEqual(s.spent, 24, accuracy: 0.0001)
    }

    func testBankOnlyWithoutAmountCountsKnownAndFlagsIncomplete() {
        let e = expense(30)
        let s = TripSpend.summarize(expenses: [e], links: [link(1500, merchant: "Shell"), link(nil, merchant: "Mystery")])
        XCTAssertEqual(s.bankOnlyCents, 1500, "known money is never dropped")
        XCTAssertEqual(s.spent, 45, accuracy: 0.0001)
        XCTAssertTrue(s.bankIncomplete)
        XCTAssertEqual(s.bankNotes, ["Some bank charges have no amount yet"])
        XCTAssertFalse(TripSpend.summarize(expenses: [e], links: nil).bankIncomplete, "not loaded is not 'incomplete'")
        XCTAssertFalse(TripSpend.summarize(expenses: [e], links: []).bankIncomplete)
        XCTAssertTrue(TripSpend.summarize(expenses: [e], links: []).bankNotes.isEmpty)
    }

    func testUnknownDismissalsFlagPossibleDuplicates() {
        let e = expense(30)
        let s = TripSpend.summarize(expenses: [e], links: [link(1500, merchant: "Shell")], dismissedPairs: nil)
        XCTAssertEqual(s.bankNotes, ["Bank charges may include duplicates"])
        XCTAssertTrue(TripSpend.summarize(expenses: [e], links: [], dismissedPairs: nil).bankNotes.isEmpty,
                      "nothing to duplicate")
        XCTAssertTrue(TripSpend.summarize(expenses: [e], links: [link(1500)], dismissedPairs: []).bankNotes.isEmpty)
    }

    func testExpenseWithoutSpentOnUsesLoggedDay() {
        var e = expense(12, "Blue Bottle coffee", on: nil)
        e.loggedAt = dateOnly(from: "2026-12-10")
        let l = link(1200, date: "2026-12-11", merchant: "Blue Bottle")
        XCTAssertNotNil(TripSpend.summarize(expenses: [e], links: [l]).match(for: e.id))
        let none = expense(12, "Blue Bottle coffee", on: nil)
        XCTAssertNil(TripSpend.summarize(expenses: [none], links: [l]).match(for: none.id), "no day at all: no guess")
    }

    func testRemovingDismissals() {
        let d = UserDefaults(suiteName: "TripSpendTests.\(UUID().uuidString)")!
        let a = UUID(), b = UUID()
        BankMatchDismissals.add(a, account: "x", defaults: d); BankMatchDismissals.add(b, account: "x", defaults: d)
        BankMatchDismissals.remove([a], account: "x", defaults: d)
        XCTAssertEqual(BankMatchDismissals.load(account: "x", defaults: d), [b])
    }

    func testDayNumber() {
        XCTAssertEqual(TripSpend.dayNumber("1970-01-01"), 0)
        XCTAssertEqual(TripSpend.dayNumber("2026-12-11")! - TripSpend.dayNumber("2026-12-10")!, 1)
        XCTAssertEqual(TripSpend.dayNumber("2027-01-01")! - TripSpend.dayNumber("2026-12-31")!, 1)
        XCTAssertNil(TripSpend.dayNumber("12/10/2026"))
    }

    func testDismissalsAreKeyedByAccount() {
        let d = UserDefaults(suiteName: "TripSpendTests.\(UUID().uuidString)")!
        let id = UUID()
        BankMatchDismissals.add(id, account: "a", defaults: d)
        XCTAssertEqual(BankMatchDismissals.load(account: "a", defaults: d), [id])
        XCTAssertTrue(BankMatchDismissals.load(account: "b", defaults: d).isEmpty)
    }

    func testLinkDecodeIsTolerant() throws {
        let json = #"""
        [{"id":"00000000-0000-0000-0000-000000000001","mode":"include","amount_cents":5240,"txn_date":"2026-12-10","merchant":"X","shared":true},
         {"id":"00000000-0000-0000-0000-000000000002","mode":"refund","amount_cents":"oops"}]
        """#
        let rows = try JSONDecoder().decode([TripTxnLink].self, from: Data(json.utf8))
        XCTAssertEqual(rows[0].mode, .include); XCTAssertEqual(rows[0].amountCents, 5240); XCTAssertTrue(rows[0].shared)
        XCTAssertNil(rows[1].mode); XCTAssertNil(rows[1].amountCents)
    }
}
