import XCTest
@testable import Horizon

/// T5: grouping order, counts, scope chips, the tab's row cap, the template offer, to-do order and
/// overdue, and the Save flow that must give Save back after a failure.
final class PackingModelTests: XCTestCase {
    private let trip = UUID()
    private func item(_ name: String, who: UUID? = nil, checked: Bool = false) -> PackingItem {
        PackingItem(tripID: trip, memberID: who, item: name, checked: checked)
    }

    func testCatchAllGroupsSortLast() {
        let titles = ["Shared", "Zed", "Other", "Each person", "Amy", "bob"].sorted(by: PackingModel.groupBefore)
        XCTAssertEqual(Array(titles.prefix(3)), ["Amy", "bob", "Zed"])
        XCTAssertEqual(titles.suffix(3), ["Each person", "Other", "Shared"])
    }

    func testCounts() {
        let c = PackingModel.counts([item("a", checked: true), item("b"), item("c", checked: true)])
        XCTAssertEqual(c, PackingModel.Counts(packed: 2, total: 3))
        XCTAssertEqual(c.fraction, 2.0 / 3.0, accuracy: 0.0001)
        XCTAssertFalse(c.isComplete)
        XCTAssertFalse(PackingModel.counts([]).isComplete)
        XCTAssertEqual(PackingModel.counts([]).fraction, 0)
        XCTAssertTrue(PackingModel.counts([item("a", checked: true)]).isComplete)
    }

    func testScopesAllThenPeopleThenSharedLast() {
        let mara = UUID(), dev = UUID(), idle = UUID()
        let items = [item("a", who: mara), item("b", who: dev), item("c")]
        let s = PackingModel.scopes(items: items, travelers: [(mara, "Mara"), (dev, "Dev"), (idle, "Idle")])
        XCTAssertEqual(s, [.all, .person(dev), .person(mara), .shared])
        XCTAssertEqual(PackingModel.scopes(items: [item("x", who: mara)], travelers: [(mara, "Mara")]),
                       [.all, .person(mara)])
    }

    func testTabRowsShowTheThreeKindsAndHidePackedLines() {
        let mara = UUID(), dev = UUID(), g = UUID(), done = UUID()
        func copy(_ name: String, _ who: UUID, _ group: UUID, checked: Bool = false) -> PackingItem {
            PackingItem(tripID: trip, memberID: who, item: name, checked: checked, packGroup: group)
        }
        let items = [item("Sunscreen"), item("Charger", who: mara), item("Hat", who: mara, checked: true),
                     item("Adapter", who: mara), copy("Socks", mara, g, checked: true), copy("Socks", dev, g),
                     copy("Boots", mara, done, checked: true), copy("Boots", dev, done, checked: true)]
        let rows = PackingModel.tabRows(items: items, scope: .all, limit: 10)
        XCTAssertEqual(rows.groups.map(\.title), [PackingModel.sharedHeading, PackingModel.eachHeading, PackingModel.oneHeading])
        XCTAssertEqual(rows.groups.map { $0.lines.map(\.name) }, [["Sunscreen"], ["Socks"], ["Adapter", "Charger"]])
        XCTAssertEqual(rows.groups[1].lines[0].counts, PackingModel.Counts(packed: 1, total: 2))
        XCTAssertEqual(rows.hidden, 0)
        let mine = PackingModel.tabRows(items: items, scope: .person(dev), limit: 10)
        XCTAssertEqual(mine.groups.map(\.title), [nil])
        XCTAssertEqual(mine.groups[0].lines.map(\.name), ["Socks"], "their copy only")
        XCTAssertEqual(mine.groups[0].lines[0].items.count, 1)
        let shared = PackingModel.tabRows(items: items, scope: .shared, limit: 10)
        XCTAssertEqual(shared.groups.flatMap(\.lines).map(\.name), ["Sunscreen"])
    }

    func testTabRowsCapCountsLinesNotCopies() {
        let g = UUID()
        let copies = (0..<4).map { _ in PackingItem(tripID: trip, memberID: UUID(), item: "Socks", packGroup: g) }
        let rows = PackingModel.tabRows(items: (1...8).map { item("Item \($0)") } + copies, scope: .all, limit: 5)
        XCTAssertEqual(rows.groups.flatMap(\.lines).count, 5)
        XCTAssertEqual(rows.hidden, 4)
    }

    func testTemplateOffer() {
        let full = PackingModel.Counts(packed: 4, total: 4)
        XCTAssertTrue(PackingModel.offersTemplate(full, dismissed: false))
        XCTAssertFalse(PackingModel.offersTemplate(full, dismissed: true))
        XCTAssertFalse(PackingModel.offersTemplate(PackingModel.Counts(packed: 3, total: 4), dismissed: false))
        XCTAssertFalse(PackingModel.offersTemplate(PackingModel.Counts(packed: 0, total: 0), dismissed: false))
    }

    func testTodoOrderUndoneFirstThenDueThenTitle() {
        let f = UUID(), cal = Calendar.current
        func d(_ day: Int) -> Date { cal.date(from: DateComponents(year: 2027, month: 1, day: day))! }
        func todo(_ t: String, due: Date? = nil, done: Bool = false) -> TripTodo {
            TripTodo(tripID: trip, familyID: f, title: t, done: done, dueDate: due, sort: 0)
        }
        let out = TodoModel.sorted([todo("Done", done: true), todo("Undated"), todo("Later", due: d(20)),
                                    todo("Soon", due: d(5))])
        XCTAssertEqual(out.map(\.title), ["Soon", "Later", "Undated", "Done"])
    }

    func testOverdueIsByCivilDay() {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 15))!
        let today = cal.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 1))!
        let yesterday = cal.date(from: DateComponents(year: 2027, month: 3, day: 9, hour: 23))!
        XCTAssertFalse(TodoModel.isOverdue(due: today, done: false, now: now))
        XCTAssertTrue(TodoModel.isOverdue(due: yesterday, done: false, now: now))
        XCTAssertFalse(TodoModel.isOverdue(due: yesterday, done: true, now: now))
        XCTAssertFalse(TodoModel.isOverdue(due: nil, done: false, now: now))
    }

    @MainActor
    func testFailedSaveGivesSaveBack() async {
        var saving: [Bool] = []
        let failed = await SaveFlow.run(setSaving: { saving.append($0) }, { false })
        XCTAssertFalse(failed)
        XCTAssertEqual(saving, [true, false], "spinner must stop after a failure")
        saving = []
        let ok = await SaveFlow.run(setSaving: { saving.append($0) }, { true })
        XCTAssertTrue(ok)
        XCTAssertEqual(saving, [true], "success leaves the sheet to dismiss")
    }
}
