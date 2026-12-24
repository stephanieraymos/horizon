import XCTest
import AppShellKit
@testable import Horizon

/// horizon#22 phase 3e: what the setup ledger says about one trip. Day keys only, no Date.
final class TripSetupSummaryTests: XCTestCase {
    private let trip = "11111111-2222-3333-4444-555555555555"
    private let other = "99999999-2222-3333-4444-555555555555"

    private func row(_ target: String, _ day: String?, outcome: String = "created", trip id: String? = nil,
                     habit: String? = nil) -> TripSetupLedgerRow {
        TripSetupLedgerRow(tripID: id ?? trip, target: target, outcome: outcome, day: day, habitID: habit)
    }

    func testCountsOnlyCreatedRowsOfThisTripPerTarget() {
        let rows = [
            row("spect_vacation", "2026-12-24"), row("spect_vacation", "2026-12-25"),
            row("spect_vacation", "2026-12-26", outcome: "declined"),
            row("spect_vacation", "2026-12-27", trip: other),
            row("orbit_habit_skip", "2026-12-24", habit: "a"), row("orbit_habit_skip", "2026-12-24", habit: "b"),
            row("mystery", "2026-12-24"),
        ]
        XCTAssertEqual(TripSetupSummary.counts(rows: rows, tripID: trip), .init(vacation: 2, habit: 2))
        XCTAssertEqual(TripSetupSummary.counts(rows: rows, tripID: trip.lowercased()), .init(vacation: 2, habit: 2))
        XCTAssertTrue(TripSetupSummary.counts(rows: [], tripID: trip).isEmpty)
    }

    func testCreatedDaysAreDistinctSortedAndValid() {
        let rows = [row("orbit_habit_skip", "2026-12-26"), row("orbit_habit_skip", "2026-12-26"),
                    row("spect_vacation", "2026-12-24"), row("spect_vacation", "2026-13-40"), row("spect_vacation", nil)]
        XCTAssertEqual(TripSetupSummary.createdDays(rows: rows, tripID: trip), ["2026-12-24", "2026-12-26"])
    }

    func testTrimOfferedOnlyForDaysAfterTheEffectiveEnd() {
        let rows = [row("spect_vacation", "2026-12-24"), row("spect_vacation", "2026-12-25"),
                    row("spect_vacation", "2026-12-26"), row("orbit_habit_skip", "2026-12-27")]
        XCTAssertNil(TripSetupSummary.trim(rows: rows, tripID: trip, departDay: "2026-12-24", effectiveEnd: "2026-12-27"))
        XCTAssertNil(TripSetupSummary.trim(rows: rows, tripID: trip, departDay: "2026-12-24", effectiveEnd: nil))
        let t = TripSetupSummary.trim(rows: rows, tripID: trip, departDay: "2026-12-24", effectiveEnd: "2026-12-25")
        XCTAssertEqual(t, .init(days: 2, keepFrom: "2026-12-24", keepTo: "2026-12-25"))
    }

    func testTrimKeepFromIsTheEarlierOfFirstCreatedAndDepart() {
        let rows = [row("spect_vacation", "2026-12-20"), row("spect_vacation", "2026-12-30")]
        XCTAssertEqual(TripSetupSummary.trim(rows: rows, tripID: trip, departDay: "2026-12-24", effectiveEnd: "2026-12-26")?.keepFrom,
                       "2026-12-20")
        XCTAssertEqual(TripSetupSummary.trim(rows: rows, tripID: trip, departDay: "2026-12-18", effectiveEnd: "2026-12-26")?.keepFrom,
                       "2026-12-18")
    }

    func testTrimIgnoresOtherTripsAndMonthBoundaries() {
        let rows = [row("spect_vacation", "2027-01-02", trip: other), row("spect_vacation", "2027-01-01")]
        XCTAssertEqual(TripSetupSummary.trim(rows: rows, tripID: trip, departDay: nil, effectiveEnd: "2026-12-31")?.days, 1)
    }

    func testMessages() {
        XCTAssertEqual(TripSetupSummary.resultMessage(undone: 4, changed: 0), "Removed 4.")
        XCTAssertEqual(TripSetupSummary.resultMessage(undone: 4, changed: 2), "Removed 4. 2 you had changed were kept.")
        XCTAssertEqual(TripSetupSummary.resultMessage(undone: 3, changed: 1), "Removed 3. 1 you had changed was kept.")
        XCTAssertEqual(TripSetupSummary.daysAfterReturn(1), "1 day is after your return.")
        XCTAssertEqual(TripSetupSummary.daysAfterReturn(3), "3 days are after your return.")
    }
}
