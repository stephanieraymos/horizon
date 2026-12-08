import Foundation

/// Who may change a trip expense / shopping item (horizon#7, family migration
/// 20261208120000_fam_trip_expenses_family_read_own_write). Everyone in the family
/// READS every row; a non-admin writes only rows they logged
/// (`logged_by = fam_my_member_id()`); an admin writes everything. Splits,
/// receipts, line items and repayments stay admin-write.
///
/// The one place the app decides this, so the UI gate matches the server's RLS.
enum TripExpensePermission {
    /// Admin, or the member who logged it. A NULL `logged_by` is admin-only, as on
    /// the server (`logged_by = fam_my_member_id()` is never true for NULL).
    static func canEdit(loggedBy: UUID?, memberID: UUID?, isAdmin: Bool) -> Bool {
        if isAdmin { return true }
        guard let memberID, let loggedBy else { return false }
        return loggedBy == memberID
    }

    /// `member == nil` means the family has not loaded yet: who she is is UNKNOWN,
    /// not "nobody", so the UI stays editable and the server's refusal (zero rows,
    /// `ExpenseWriteRefused`) is reported if she really may not write it. Gating on
    /// nil made every item read-only for an admin until the roster arrived.
    static func canEdit(_ expense: Expense, member: FamilyMember?) -> Bool {
        guard let member else { return true }
        return canEdit(loggedBy: expense.loggedBy, memberID: member.id, isAdmin: member.isAdmin)
    }

    /// Whether a save carries a real split change. Compared as a multiset of
    /// (member, cents): the editor rebuilds split rows with fresh ids on every
    /// save, so ids say nothing about whether the split changed.
    static func splitsChanged(old: [ExpenseSplit], new: [ExpenseSplit]) -> Bool {
        func key(_ splits: [ExpenseSplit]) -> [String] {
            splits.map { "\($0.memberID.uuidString)|\(Int(($0.amount * 100).rounded()))" }.sorted()
        }
        return key(old) != key(new)
    }

    /// The split delete+insert runs only for an admin (who may write splits) or when
    /// the splits really changed. A non-admin saving their own item with untouched
    /// splits must not touch `fam_expense_splits`, which RLS refuses them.
    static func shouldRewriteSplits(old: [ExpenseSplit], new: [ExpenseSplit], isAdmin: Bool) -> Bool {
        isAdmin || splitsChanged(old: old, new: new)
    }
}

/// An RLS-filtered UPDATE/DELETE on `fam_trip_expenses` answers 2xx with no rows.
struct ExpenseWriteRefused: LocalizedError {
    var errorDescription: String? {
        "Only a family admin or the person who added it can change this item."
    }
}
