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

    // MARK: Effective end (finding 8: Trip Mode ended before it began)

    private func candidate(_ start: String, _ end: String) -> TripModeCandidate {
        TripModeCandidate(id: trip, startDay: start, endDay: end, isTrip: true, isArchived: false, isTraveller: true)
    }

    private func override(start: String? = nil, end: String?) -> TripModeOverrideDays {
        TripModeOverrideDays(tripID: trip, startsOn: start, endsOn: end)
    }

    func testEffectiveEndIsTheWindowEndOrTheTripEnd() {
        let c = candidate("2026-12-24", "2026-12-28")
        XCTAssertEqual(TripSetupSummary.effectiveEnd(candidate: c, override: nil), "2026-12-28")
        XCTAssertEqual(TripSetupSummary.effectiveEnd(candidate: c, override: override(end: "2026-12-26")), "2026-12-26")
    }

    func testEndedBeforeItBeganOffersTrimToThatEndNotTheTripEnd() {
        let c = candidate("2026-12-24", "2026-12-28")
        // The rule drops the window (ended the day before departure)...
        let o = override(end: "2026-12-23")
        XCTAssertNil(TripModeRule.window(for: c, override: o))
        // ...but the trim offer still uses her end, so the created days are offered for removal.
        XCTAssertEqual(TripSetupSummary.effectiveEnd(candidate: c, override: o), "2026-12-23")
        let rows = [row("spect_vacation", "2026-12-24"), row("spect_vacation", "2026-12-25")]
        XCTAssertEqual(TripSetupSummary.trim(rows: rows, tripID: trip, departDay: "2026-12-24", effectiveEnd: "2026-12-23"),
                       .init(days: 2, keepFrom: "2026-12-24", keepTo: "2026-12-23"))
        // The old fallback to the trip's own end would have kept them.
        XCTAssertNil(TripSetupSummary.trim(rows: rows, tripID: trip, departDay: "2026-12-24", effectiveEnd: "2026-12-28"))
    }

    func testEarlyStartMovesTheBeganBoundary() {
        let c = candidate("2026-12-24", "2026-12-28")
        // Started early on the 22nd and ended on the 21st: ended before it began.
        XCTAssertEqual(TripSetupSummary.effectiveEnd(candidate: c, override: override(start: "2026-12-22", end: "2026-12-21")), "2026-12-21")
        // The 22nd ending is a one-day window, not "before it began".
        XCTAssertEqual(TripSetupSummary.effectiveEnd(candidate: c, override: override(start: "2026-12-22", end: "2026-12-22")), "2026-12-22")
    }

    func testStaleOrIrrelevantOverridesFallBackToTheTripEnd() {
        let c = candidate("2026-12-24", "2026-12-28")
        XCTAssertEqual(TripSetupSummary.effectiveEnd(candidate: c, override: override(end: "2026-12-20")), "2026-12-28")  // stale
        XCTAssertEqual(TripSetupSummary.effectiveEnd(candidate: c, override: override(end: "2026-12-30")), "2026-12-28")  // not early
        let notMe = TripModeCandidate(id: trip, startDay: "2026-12-24", endDay: "2026-12-28", isTrip: true, isArchived: false, isTraveller: false)
        XCTAssertEqual(TripSetupSummary.effectiveEnd(candidate: notMe, override: override(end: "2026-12-23")), "2026-12-28")
    }
}
