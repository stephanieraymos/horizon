import XCTest
@testable import Horizon

/// horizon#7: the one rule deciding who may change a trip expense, matching the
/// `fam_trip_expenses` RLS (admin, or `logged_by = fam_my_member_id()`), and the
/// decision to rewrite splits only when they changed or the saver is an admin.
final class TripExpensePermissionTests: XCTestCase {
    private let me = UUID()
    private let other = UUID()
    private let expenseID = UUID()

    // MARK: canEdit

    func testAdminCanEditAnything() {
        XCTAssertTrue(TripExpensePermission.canEdit(loggedBy: other, memberID: me, isAdmin: true))
        XCTAssertTrue(TripExpensePermission.canEdit(loggedBy: nil, memberID: me, isAdmin: true))
    }

    func testMemberCanEditOwnItem() {
        XCTAssertTrue(TripExpensePermission.canEdit(loggedBy: me, memberID: me, isAdmin: false))
    }

    func testMemberCannotEditSomeoneElsesItem() {
        XCTAssertFalse(TripExpensePermission.canEdit(loggedBy: other, memberID: me, isAdmin: false))
    }

    /// NULL `logged_by` never equals `fam_my_member_id()` on the server.
    func testUnloggedItemIsAdminOnly() {
        XCTAssertFalse(TripExpensePermission.canEdit(loggedBy: nil, memberID: me, isAdmin: false))
    }

    /// Before the family loads (no current member) nothing is editable for a non-admin.
    func testNoCurrentMemberCannotEdit() {
        XCTAssertFalse(TripExpensePermission.canEdit(loggedBy: me, memberID: nil, isAdmin: false))
        XCTAssertFalse(TripExpensePermission.canEdit(loggedBy: nil, memberID: nil, isAdmin: false))
    }

    /// The view-level overload treats an unloaded member as unknown (editable; the
    /// server refusal reports), never as read-only.
    func testExpenseOverloadTreatsUnloadedMemberAsUnknown() {
        let mine = Expense(tripID: UUID(), loggedBy: me)
        XCTAssertTrue(TripExpensePermission.canEdit(mine, member: nil))
    }

    // MARK: splitsChanged

    private func split(_ member: UUID, _ amount: Double) -> ExpenseSplit {
        ExpenseSplit(expenseID: expenseID, memberID: member, amount: amount)
    }

    /// The editor rebuilds split rows with fresh ids; that alone is not a change.
    func testSameSplitsWithNewIDsAreUnchanged() {
        let old = [split(me, 10), split(other, 15.5)]
        let new = [split(other, 15.5), split(me, 10)]
        XCTAssertFalse(TripExpensePermission.splitsChanged(old: old, new: new))
    }

    func testChangedAmountIsAChange() {
        XCTAssertTrue(TripExpensePermission.splitsChanged(old: [split(me, 10)], new: [split(me, 12)]))
    }

    func testAddedOrRemovedMemberIsAChange() {
        XCTAssertTrue(TripExpensePermission.splitsChanged(old: [split(me, 10)],
                                                          new: [split(me, 5), split(other, 5)]))
        XCTAssertTrue(TripExpensePermission.splitsChanged(old: [split(me, 5), split(other, 5)],
                                                          new: [split(me, 10)]))
        XCTAssertTrue(TripExpensePermission.splitsChanged(old: [split(me, 10)], new: []))
    }

    func testSubCentFloatNoiseIsNotAChange() {
        XCTAssertFalse(TripExpensePermission.splitsChanged(old: [split(me, 0.1 + 0.2)], new: [split(me, 0.3)]))
    }

    func testNoSplitsEitherSideIsUnchanged() {
        XCTAssertFalse(TripExpensePermission.splitsChanged(old: [], new: []))
    }

    // MARK: shouldRewriteSplits

    func testNonAdminWithUntouchedSplitsDoesNotRewrite() {
        let old = [split(me, 10)]
        XCTAssertFalse(TripExpensePermission.shouldRewriteSplits(old: old, new: [split(me, 10)], isAdmin: false))
    }

    func testNonAdminWithChangedSplitsRewrites() {
        XCTAssertTrue(TripExpensePermission.shouldRewriteSplits(old: [split(me, 10)], new: [split(me, 8)], isAdmin: false))
    }

    func testAdminAlwaysRewrites() {
        XCTAssertTrue(TripExpensePermission.shouldRewriteSplits(old: [split(me, 10)], new: [split(me, 10)], isAdmin: true))
    }
}
