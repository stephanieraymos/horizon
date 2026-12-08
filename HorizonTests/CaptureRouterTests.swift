import XCTest
@testable import Horizon

/// horizon#5: date phrases, input splitting, mapping, routing and fallback.
final class CaptureRouterTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        c.firstWeekday = 1
        return c
    }()

    /// Wednesday 10 March 2027, mid-afternoon.
    private var today: Date {
        calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 15))!
    }

    private func due(_ phrase: String?) -> ParsedDue? {
        CaptureDatePhrase.resolve(phrase, today: today, calendar: calendar)
    }

    private func assertDate(_ phrase: String, _ expected: String, line: UInt = #line) {
        let d = due(phrase)
        XCTAssertEqual(d?.anchor, "none", phrase, line: line)
        XCTAssertEqual(d?.date, expected, phrase, line: line)
    }

    private func assertAnchor(_ phrase: String, _ anchor: String, _ offset: Int, line: UInt = #line) {
        let d = due(phrase)
        XCTAssertEqual(d?.anchor, anchor, phrase, line: line)
        XCTAssertEqual(d?.offsetDays, offset, phrase, line: line)
        XCTAssertNil(d?.date, phrase, line: line)
    }

    // MARK: Dates

    func testCalendarRelativePhrasesBecomeExplicitDates() {
        assertDate("today", "2027-03-10")
        assertDate("tonight", "2027-03-10")
        assertDate("tomorrow", "2027-03-11")
        assertDate("the day after tomorrow", "2027-03-12")
        assertDate("in 3 days", "2027-03-13")
        assertDate("in two weeks", "2027-03-24")
        assertDate("next week", "2027-03-17")
    }

    func testWeekdaysExcludeTodayAndNextMeansNextWeek() {
        assertDate("friday", "2027-03-12")
        assertDate("on Friday", "2027-03-12")
        assertDate("this friday", "2027-03-12")
        assertDate("next friday", "2027-03-19")
        // Today is Wednesday: "wednesday" is next week's.
        assertDate("wednesday", "2027-03-17")
        assertDate("monday", "2027-03-15")
    }

    func testLiteralDatesPickTheNextOccurrence() {
        assertDate("2027-06-03", "2027-06-03")
        assertDate("June 3", "2027-06-03")
        assertDate("june 3rd", "2027-06-03")
        assertDate("3 June", "2027-06-03")
        assertDate("6/3", "2027-06-03")
        assertDate("6/3/27", "2027-06-03")
        // Already past this year → next year.
        assertDate("March 1", "2028-03-01")
        // Today counts as "on or after today".
        assertDate("March 10", "2027-03-10")
        XCTAssertNil(due("2/30"), "an impossible date must not roll over")
    }

    func testTripRelativePhrasesAnchorToDepartureOrReturn() {
        assertAnchor("the night before we leave", "departure", -1)
        assertAnchor("day before the trip", "departure", -1)
        assertAnchor("two days before we leave", "departure", -2)
        assertAnchor("a week before the trip", "departure", -7)
        assertAnchor("the day we leave", "departure", 0)
        assertAnchor("morning of", "departure", 0)
        assertAnchor("before we leave", "departure", -1)
        assertAnchor("when we get back", "return", 0)
        assertAnchor("the day after we get back", "return", 1)
        assertAnchor("3 days after we get home", "return", 3)
    }

    func testNextWeekdayAcrossTheYearBoundary() {
        // Tuesday 29 Dec 2026: Friday 1 Jan 2027 is in THIS week (Sun 27 Dec – Sat 2 Jan),
        // so "next friday" is 8 Jan, and plain "friday" is 1 Jan.
        let tue = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 9))!
        XCTAssertEqual(CaptureDatePhrase.resolve("next friday", today: tue, calendar: calendar)?.date, "2027-01-08")
        XCTAssertEqual(CaptureDatePhrase.resolve("friday", today: tue, calendar: calendar)?.date, "2027-01-01")
        // Thursday 31 Dec: "next sunday" is 3 Jan, which already starts next week.
        let thu = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9))!
        XCTAssertEqual(CaptureDatePhrase.resolve("next sunday", today: thu, calendar: calendar)?.date, "2027-01-03")
    }

    func testAfterTheTripCountsFromTheReturn() {
        assertAnchor("a couple of days after the trip", "return", 2)
        assertAnchor("the day after the trip", "return", 1)
        assertAnchor("a week after the trip", "return", 7)
        XCTAssertNil(due("after the trip"), "no particular day: left for review")
        XCTAssertNotEqual(due("after the trip")?.anchor, "departure")
        // "before the trip" still counts from departure.
        assertAnchor("a week before the trip", "departure", -7)
    }

    func testTheWeekBeforeIsSevenDays() {
        assertAnchor("the week before we leave", "departure", -7)
        assertAnchor("the week after we get back", "return", 7)
        // "the day before" is unchanged.
        assertAnchor("the day before we leave", "departure", -1)
    }

    func testUnknownOrEmptyPhrasesGiveNoDate() {
        XCTAssertNil(due(nil))
        XCTAssertNil(due(""))
        XCTAssertNil(due("   "))
        XCTAssertNil(due("someday"))
        XCTAssertNil(due("soon"))
        XCTAssertNil(due("we may need it"), "'may' is a month only beside a number")
    }

    func testSamePhraseAlwaysGivesSameAnswer() {
        let a = due("next friday"), b = due("next friday")
        XCTAssertEqual(a?.date, b?.date)
    }

    // MARK: Input

    func testShortNoteIsOneChunk() {
        XCTAssertEqual(CaptureInput.chunks("Pack sunscreen. Buy milk."), ["Pack sunscreen. Buy milk."])
        XCTAssertEqual(CaptureInput.chunks("   \n "), [])
    }

    func testLongNoteSplitsOnSentencesWithinTheLimit() {
        let sentence = "Pack the blue swimsuit and goggles for the kids."
        let text = Array(repeating: sentence, count: 40).joined(separator: " ")
        let chunks = CaptureInput.chunks(text, limit: 200)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 200 }, "\(chunks.map(\.count))")
        // Nothing lost: every sentence is still there, whole.
        XCTAssertEqual(chunks.joined(separator: " ").components(separatedBy: sentence).count - 1, 40)
    }

    func testOverlongSentenceSplitsOnCommasThenSpaces() {
        let list = (1...60).map { "item\($0)" }.joined(separator: ", ")
        let chunks = CaptureInput.chunks(list, limit: 100)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 100 }, "\(chunks.map(\.count))")
        let words = chunks.joined(separator: " ").components(separatedBy: CharacterSet(charactersIn: ", ")).filter { !$0.isEmpty }
        XCTAssertEqual(words, (1...60).map { "item\($0)" })

        let noCommas = Array(repeating: "word", count: 100).joined(separator: " ")
        XCTAssertTrue(CaptureInput.chunks(noCommas, limit: 50).allSatisfy { $0.count <= 50 })
    }

    // MARK: Mapping

    func testMappingMatchesTheEdgeFunctionContract() {
        let raw = OnDeviceCaptureRaw(
            packing: [.init(item: " sunscreen ", person: "Me"),
                      .init(item: "goggles", person: "maya"),
                      .init(item: "snacks", person: "the kids"),
                      .init(item: "  ", person: "me")],
            todos: [.init(title: "Water the plants", when: "the night before we leave"),
                    .init(title: "Call the vet", when: "friday"),
                    .init(title: "Pay bills", when: "eventually"),
                    .init(title: "", when: "today")],
            shopping: [.init(item: "milk", store: " Costco ", quantity: "2"),
                       .init(item: "eggs", store: "", quantity: nil)])
        let out = OnDeviceCaptureMapping.parsedCapture([raw, OnDeviceCaptureRaw()], travelers: ["Maya", "Leo"],
                                                       today: today, calendar: calendar)
        XCTAssertEqual(out.packing.map(\.item), ["sunscreen", "goggles", "snacks"])
        XCTAssertEqual(out.packing.map(\.person), ["me", "Maya", "everyone"])
        XCTAssertEqual(out.todos.map(\.title), ["Water the plants", "Call the vet", "Pay bills"])
        XCTAssertEqual(out.todos[0].due?.anchor, "departure")
        XCTAssertEqual(out.todos[0].due?.offsetDays, -1)
        XCTAssertEqual(out.todos[1].due?.date, "2027-03-12")
        XCTAssertNil(out.todos[2].due)
        XCTAssertEqual(out.shopping.map(\.item), ["milk", "eggs"])
        XCTAssertEqual(out.shopping[0].store, "Costco")
        XCTAssertEqual(out.shopping[0].quantity, "2")
        XCTAssertNil(out.shopping[1].store)
    }

    func testPersonNormalisation() {
        XCTAssertEqual(OnDeviceCaptureMapping.person("I", travelers: []), "me")
        XCTAssertEqual(OnDeviceCaptureMapping.person("myself", travelers: []), "me")
        XCTAssertEqual(OnDeviceCaptureMapping.person("LEO", travelers: ["Leo"]), "Leo")
        XCTAssertEqual(OnDeviceCaptureMapping.person("everyone", travelers: ["Leo"]), "everyone")
        XCTAssertEqual(OnDeviceCaptureMapping.person("Grandma", travelers: ["Leo"]), "everyone")
    }

    // MARK: Routing

    private let context = CaptureParser.Context(travelers: [], currentMemberName: nil, stores: [],
                                                packingCategories: [], departDate: nil, returnDate: nil,
                                                tripName: nil)

    private static func capture(_ item: String) -> ParsedCapture {
        var c = ParsedCapture()
        c.packing = [ParsedPacking(item: item, person: "everyone")]
        return c
    }

    private struct ModelBroke: Error {}

    /// Counts calls so a test can prove which engine ran.
    private final class Calls: @unchecked Sendable {
        var onDevice = 0, server = 0
    }

    private func router(on: Bool, onDevice: CaptureRouter.Engine?, calls: Calls,
                        server: CaptureRouter.Engine? = nil) -> CaptureRouter {
        // Typed lets, not closure literals inline: the 27.2 compiler crashes on the latter.
        var wrappedOnDevice: CaptureRouter.Engine?
        if let onDevice {
            let counted: CaptureRouter.Engine = { text, ctx in
                calls.onDevice += 1
                return try await onDevice(text, ctx)
            }
            wrappedOnDevice = counted
        }
        let defaultServer: CaptureRouter.Engine = { _, _ in CaptureRouterTests.capture("from server") }
        let serverEngine: CaptureRouter.Engine = server ?? defaultServer
        let countedServer: CaptureRouter.Engine = { text, ctx in
            calls.server += 1
            return try await serverEngine(text, ctx)
        }
        return CaptureRouter(useOnDevice: on, onDevice: wrappedOnDevice, onDeviceTag: "on_device:test",
                             server: countedServer)
    }

    func testSwitchOffNeverTouchesTheModel() async throws {
        let calls = Calls()
        let r = router(on: false, onDevice: { _, _ in Self.capture("device") }, calls: calls)
        let result = try await r.parse(text: "pack socks", context: context)
        XCTAssertEqual(calls.onDevice, 0)
        XCTAssertEqual(calls.server, 1)
        XCTAssertEqual(result.parsedBy, CaptureRouter.serverTag)
        XCTAssertNil(result.fallbackReason)
    }

    func testSwitchOnUsesTheModelAndTagsIt() async throws {
        let calls = Calls()
        let r = router(on: true, onDevice: { _, _ in Self.capture("device") }, calls: calls)
        let result = try await r.parse(text: "pack socks", context: context)
        XCTAssertEqual(calls.server, 0)
        XCTAssertEqual(result.parsedBy, "on_device:test")
        XCTAssertEqual(result.capture.packing.first?.item, "device")
    }

    func testUnavailableModelFallsBack() async throws {
        let calls = Calls()
        let result = try await router(on: true, onDevice: nil, calls: calls).parse(text: "x", context: context)
        XCTAssertEqual(result.parsedBy, CaptureRouter.serverTag)
        XCTAssertEqual(result.fallbackReason, "unavailable")
        XCTAssertEqual(calls.server, 1)
    }

    func testModelErrorFallsBackToServer() async throws {
        let calls = Calls()
        let r = router(on: true, onDevice: { _, _ in throw ModelBroke() }, calls: calls)
        let result = try await r.parse(text: "x", context: context)
        XCTAssertEqual(calls.onDevice, 1)
        XCTAssertEqual(calls.server, 1)
        XCTAssertEqual(result.parsedBy, CaptureRouter.serverTag)
        XCTAssertEqual(result.fallbackReason, "ModelBroke")
        XCTAssertEqual(result.capture.packing.first?.item, "from server")
    }

    func testEmptyModelResultFallsBack() async throws {
        let calls = Calls()
        let r = router(on: true, onDevice: { _, _ in ParsedCapture() }, calls: calls)
        let result = try await r.parse(text: "x", context: context)
        XCTAssertEqual(result.fallbackReason, "empty")
        XCTAssertEqual(calls.server, 1)
    }

    func testTooLongNoteSkipsTheModel() async throws {
        let calls = Calls()
        let r = router(on: true, onDevice: { _, _ in Self.capture("device") }, calls: calls)
        let long = String(repeating: "a", count: CaptureInput.maxOnDeviceCharacters + 1)
        let result = try await r.parse(text: long, context: context)
        XCTAssertEqual(calls.onDevice, 0)
        XCTAssertEqual(result.fallbackReason, "too_long")
    }

    /// The model on the iOS 27.0 simulator never returned (2026-12-08); a stuck
    /// model must not hang Quick Add.
    func testHungModelTimesOutToServer() async throws {
        let calls = Calls()
        let hang: CaptureRouter.Engine = { _, _ in
            try await Task.sleep(for: .seconds(30))
            return Self.capture("device")
        }
        var r = router(on: true, onDevice: hang, calls: calls)
        r.onDeviceTimeout = .milliseconds(200)
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await r.parse(text: "x", context: context)
        XCTAssertLessThan(clock.now - start, .seconds(5))
        XCTAssertEqual(result.fallbackReason, "timeout")
        XCTAssertEqual(result.parsedBy, CaptureRouter.serverTag)
        XCTAssertEqual(calls.server, 1)
    }

    func testCancellationIsNotAFallback() async {
        let calls = Calls()
        let r = router(on: true, onDevice: { _, _ in throw CancellationError() }, calls: calls)
        do {
            _ = try await r.parse(text: "x", context: context)
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(calls.server, 0)
    }

    @MainActor func testServerErrorReachesFriendlyErrorUnchanged() async {
        let calls = Calls()
        let r = router(on: true, onDevice: { _, _ in throw ModelBroke() }, calls: calls,
                       server: { _, _ in throw CaptureServerError(message: "Missing ANTHROPIC_API_KEY") })
        do {
            _ = try await r.parse(text: "x", context: context)
            XCTFail("expected the server error")
        } catch {
            XCTAssertTrue(error is CaptureServerError)
            XCTAssertTrue(QuickCaptureView.friendlyError(error).contains("ANTHROPIC_API_KEY secret"))
        }
    }

    // MARK: Errors and log

    @MainActor func testFriendlyErrorCases() {
        XCTAssertEqual(QuickCaptureView.friendlyError(CaptureServerError(message: "Note too long.")), "Note too long.")
        XCTAssertTrue(QuickCaptureView.friendlyError(CaptureServerError(message: "anthropic_api_key missing"))
            .contains("add the ANTHROPIC_API_KEY secret"))
        XCTAssertEqual(QuickCaptureView.friendlyError(URLError(.notConnectedToInternet)),
                       "Something went wrong reaching the parser. Check your connection and try again.")
    }

    func testParseLogKeepsOnlyTheLastHundredAndNoText() throws {
        let suite = "CaptureRouterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for i in 0..<105 {
            CaptureParseLog.record(.init(at: Date(timeIntervalSince1970: Double(i)), parsedBy: "on_device:test",
                                         fallbackReason: nil, milliseconds: i, items: 1), defaults: defaults)
        }
        let entries = CaptureParseLog.entries(defaults: defaults)
        XCTAssertEqual(entries.count, CaptureParseLog.maxEntries)
        XCTAssertEqual(entries.first?.milliseconds, 5)
        XCTAssertEqual(entries.last?.milliseconds, 104)
    }
}
