import XCTest
@testable import Horizon

/// The gate for turning on the on-device Quick Add parser (horizon#5, under
/// workout-tracker-ios#12). Written BEFORE any result was seen; do not move it
/// to fit a run. The Settings switch stays default-off until a run on a real
/// Apple Intelligence device meets every bar.
enum CaptureEvalGate {
    /// Items matched both ways (2·matched / (expected + returned)), over the set.
    static let minItemAgreement = 0.90
    /// Share of notes the model answered with something (no throw, not empty).
    static let minCoverage = 0.50
    /// Share of matched todos whose resolved due agrees with the expected one.
    static let minDateAgreement = 0.90
}

/// One eval note and what an accepted result would contain. The built-in set
/// is made up; no family note or item is in the repo.
struct CaptureEvalCase: Codable {
    var text: String
    var travelers: [String] = []
    var packing: [String] = []
    var todos: [Todo] = []
    var shopping: [String] = []

    struct Todo: Codable {
        var title: String
        /// "departure:-1", "return:0", "date:2027-03-12", or nil for no due date.
        var due: String?
    }
}

enum CaptureEvalScore {
    struct Totals {
        var expected = 0, returned = 0, matched = 0
        var datesChecked = 0, datesAgreed = 0
        var answered = 0, cases = 0
        var itemAgreement: Double { expected + returned == 0 ? 1 : 2 * Double(matched) / Double(expected + returned) }
        var dateAgreement: Double { datesChecked == 0 ? 1 : Double(datesAgreed) / Double(datesChecked) }
        var coverage: Double { cases == 0 ? 0 : Double(answered) / Double(cases) }
        var passes: Bool {
            itemAgreement >= CaptureEvalGate.minItemAgreement
                && coverage >= CaptureEvalGate.minCoverage
                && dateAgreement >= CaptureEvalGate.minDateAgreement
        }
    }

    static func normalise(_ s: String) -> String {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Same item if, normalised, one contains the other ("sunscreen" ~ "kids sunscreen").
    static func same(_ a: String, _ b: String) -> Bool {
        let x = normalise(a), y = normalise(b)
        return !x.isEmpty && !y.isEmpty && (x == y || x.contains(y) || y.contains(x))
    }

    static func dueKey(_ due: ParsedDue?) -> String? {
        guard let due else { return nil }
        if let d = due.date { return "date:\(d)" }
        return "\(due.anchor):\(due.offsetDays)"
    }

    /// Greedy one-to-one matching; returns matched pairs (expected index, returned index).
    static func match(_ expected: [String], _ returned: [String]) -> [(Int, Int)] {
        var used = Set<Int>(), pairs: [(Int, Int)] = []
        for (i, e) in expected.enumerated() {
            if let j = returned.indices.first(where: { !used.contains($0) && same(e, returned[$0]) }) {
                used.insert(j); pairs.append((i, j))
            }
        }
        return pairs
    }

    static func add(_ c: CaptureEvalCase, _ got: ParsedCapture?, to t: inout Totals) {
        t.cases += 1
        let expectedCount = c.packing.count + c.todos.count + c.shopping.count
        t.expected += expectedCount
        guard let got, !got.isEmpty else { return }
        t.answered += 1
        t.returned += got.packing.count + got.todos.count + got.shopping.count
        t.matched += match(c.packing, got.packing.map(\.item)).count
        t.matched += match(c.shopping, got.shopping.map(\.item)).count
        for (i, j) in match(c.todos.map(\.title), got.todos.map(\.title)) {
            t.matched += 1
            t.datesChecked += 1
            if c.todos[i].due == dueKey(got.todos[j].due) { t.datesAgreed += 1 }
        }
    }

    /// Fixed "today" for the built-in set (Wednesday 10 March 2027, Los Angeles).
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        c.firstWeekday = 1
        return c
    }
    static var today: Date { calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 15))! }

    static let builtIn: [CaptureEvalCase] = [
        .init(text: "Pack sunscreen and the beach towels. Buy milk and eggs at Costco.",
              packing: ["sunscreen", "beach towels"], shopping: ["milk", "eggs"]),
        .init(text: "Remember to water the plants the night before we leave and charge the camera.",
              todos: [.init(title: "water the plants", due: "departure:-1"), .init(title: "charge the camera", due: nil)]),
        .init(text: "Leo needs his swim goggles. I need my reading glasses.",
              travelers: ["Leo", "Maya"], packing: ["swim goggles", "reading glasses"]),
        .init(text: "Call the kennel on Friday to confirm the dog's booking.",
              todos: [.init(title: "call the kennel", due: "date:2027-03-12")]),
        .init(text: "Get two bags of ice and some firewood at the grocery store, and pack the lantern.",
              packing: ["lantern"], shopping: ["ice", "firewood"]),
        .init(text: "Book airport parking tomorrow. Print the boarding passes the day we leave.",
              todos: [.init(title: "book airport parking", due: "date:2027-03-11"),
                      .init(title: "print the boarding passes", due: "departure:0")]),
        .init(text: "Bring rain jackets for everyone, hiking boots, and a first aid kit.",
              packing: ["rain jackets", "hiking boots", "first aid kit"]),
        .init(text: "Pick up sandwiches at the deli. Pay the house sitter when we get back.",
              todos: [.init(title: "pay the house sitter", due: "return:0")], shopping: ["sandwiches"]),
        .init(text: "Pack phone chargers, the power bank and headphones. Download the offline maps next Friday.",
              packing: ["phone chargers", "power bank", "headphones"],
              todos: [.init(title: "download the offline maps", due: "date:2027-03-19")]),
        .init(text: "Maya wants her stuffed rabbit. Buy diapers and wipes at Target.",
              travelers: ["Leo", "Maya"], packing: ["stuffed rabbit"], shopping: ["diapers", "wipes"]),
    ]

    /// An optional local set (never committed): a JSON array of `CaptureEvalCase`
    /// at the path in HORIZON_CAPTURE_EVAL_FILE (pass it to xcodebuild as
    /// TEST_RUNNER_HORIZON_CAPTURE_EVAL_FILE).
    static func localSet() -> [CaptureEvalCase] {
        guard let path = ProcessInfo.processInfo.environment["HORIZON_CAPTURE_EVAL_FILE"],
              let data = FileManager.default.contents(atPath: path) else { return [] }
        return (try? JSONDecoder().decode([CaptureEvalCase].self, from: data)) ?? []
    }
}

final class CaptureEvalTests: XCTestCase {
    func testGateWasSetAboveACoinFlip() {
        XCTAssertGreaterThanOrEqual(CaptureEvalGate.minItemAgreement, 0.9)
        XCTAssertGreaterThanOrEqual(CaptureEvalGate.minCoverage, 0.5)
        XCTAssertGreaterThanOrEqual(CaptureEvalGate.minDateAgreement, 0.9)
    }

    /// The scorer itself, on a hand-built answer, so a passing gate means what it says.
    func testScoringCountsMatchesMissesAndDates() {
        let c = CaptureEvalCase(text: "", packing: ["sunscreen", "towels"],
                                todos: [.init(title: "water the plants", due: "departure:-1")],
                                shopping: ["milk"])
        var got = ParsedCapture()
        got.packing = [ParsedPacking(item: "Sunscreen", person: "everyone"),
                       ParsedPacking(item: "hat", person: "me")]
        got.todos = [ParsedTodo(title: "Water the plants", due: ParsedDue(anchor: "departure", offsetDays: 0, date: nil))]
        got.shopping = [ParsedShopping(item: "milk", store: nil, quantity: nil)]
        var t = CaptureEvalScore.Totals()
        CaptureEvalScore.add(c, got, to: &t)
        XCTAssertEqual(t.expected, 4)
        XCTAssertEqual(t.returned, 4)
        XCTAssertEqual(t.matched, 3)
        XCTAssertEqual(t.itemAgreement, 0.75, accuracy: 0.0001)
        XCTAssertEqual(t.dateAgreement, 0, accuracy: 0.0001)

        CaptureEvalScore.add(c, nil, to: &t)
        XCTAssertEqual(t.coverage, 0.5, accuracy: 0.0001)
        XCTAssertFalse(t.passes)
    }

    /// The built-in set's expected dates are what the code resolver gives, so a
    /// date miss in a live run is the model's phrase extraction, not the resolver.
    func testBuiltInExpectedDatesAgreeWithTheResolver() {
        let phrases: [(String, String)] = [
            ("the night before we leave", "departure:-1"), ("on Friday", "date:2027-03-12"),
            ("tomorrow", "date:2027-03-11"), ("the day we leave", "departure:0"),
            ("when we get back", "return:0"), ("next Friday", "date:2027-03-19"),
        ]
        for (phrase, key) in phrases {
            let due = CaptureDatePhrase.resolve(phrase, today: CaptureEvalScore.today, calendar: CaptureEvalScore.calendar)
            XCTAssertEqual(CaptureEvalScore.dueKey(due), key, phrase)
        }
    }

    /// The live run. Skipped where the system model can't run (most simulators,
    /// devices without Apple Intelligence). Prints the measurement and the
    /// gate's verdict; a FAIL keeps the switch off, it is not a broken build.
    func testOnDeviceModelAgainstTheGate() async throws {
        // Opt-in: on the iOS 27.0 simulator the model reports available but never
        // returns, which hung the whole suite. Run with TEST_RUNNER_HORIZON_CAPTURE_EVAL_LIVE=1.
        guard ProcessInfo.processInfo.environment["HORIZON_CAPTURE_EVAL_LIVE"] == "1" else {
            throw XCTSkip("Live eval is opt-in (HORIZON_CAPTURE_EVAL_LIVE=1); unmeasured in this run.")
        }
        guard OnDeviceCaptureParser.isAvailable else {
            throw XCTSkip("On-device model unavailable here; the eval is unmeasured on this runtime.")
        }
        let set = CaptureEvalScore.builtIn + CaptureEvalScore.localSet()
        var t = CaptureEvalScore.Totals()
        var failures: [String: Int] = [:]
        let clock = ContinuousClock()
        var elapsed: Duration = .zero
        for c in set {
            let ctx = CaptureParser.Context(travelers: c.travelers, currentMemberName: nil, stores: [],
                                            packingCategories: [], departDate: nil, returnDate: nil, tripName: nil)
            var got: ParsedCapture?
            let start = clock.now
            do {
                let text = c.text
                got = try await CaptureDeadline.run(.seconds(60)) {
                    try await OnDeviceCaptureParser.parse(text: text, context: ctx, today: CaptureEvalScore.today)
                }
            } catch {
                failures[String(describing: type(of: error)), default: 0] += 1
            }
            elapsed += clock.now - start
            CaptureEvalScore.add(c, got, to: &t)
        }
        let ms = set.isEmpty ? 0 : Int(elapsed.components.seconds * 1000 / Int64(set.count))
        print("""
        CaptureEval: cases=\(t.cases) items=\(String(format: "%.3f", t.itemAgreement)) \
        coverage=\(String(format: "%.3f", t.coverage)) dates=\(String(format: "%.3f", t.dateAgreement)) \
        avg_ms≈\(ms) failures=\(failures) verdict=\(t.passes ? "PASS" : "FAIL") \
        tag=\(OnDeviceCaptureParser.parsedByTag)
        """)
    }
}
