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
        let titles = ["Everyone", "Zed", "Other", "Amy", "bob"].sorted(by: PackingModel.groupBefore)
        XCTAssertEqual(Array(titles.prefix(3)), ["Amy", "bob", "Zed"])
        XCTAssertEqual(Set(titles.suffix(2)), ["Everyone", "Other"])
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

    func testScopesAllThenPeopleThenEveryoneLast() {
        let mara = UUID(), dev = UUID(), idle = UUID()
        let items = [item("a", who: mara), item("b", who: dev), item("c")]
        let s = PackingModel.scopes(items: items, travelers: [(mara, "Mara"), (dev, "Dev"), (idle, "Idle")])
        XCTAssertEqual(s, [.all, .person(dev), .person(mara), .everyone])
        XCTAssertEqual(PackingModel.scopes(items: [item("x", who: mara)], travelers: [(mara, "Mara")]),
                       [.all, .person(mara)])
    }

    func testTabRowsGroupEveryoneLastAndHideCheckedItems() {
        let mara = UUID()
        let items = [item("Sunscreen"), item("Charger", who: mara), item("Hat", who: mara, checked: true),
                     item("Adapter", who: mara)]
        let rows = PackingModel.tabRows(items: items, scope: .all, name: { $0 == mara ? "Mara" : nil }, limit: 10)
        XCTAssertEqual(rows.groups.map(\.title), ["Mara", "Everyone"])
        XCTAssertEqual(rows.groups[0].items.map(\.item), ["Adapter", "Charger"])
        XCTAssertEqual(rows.hidden, 0)
        let mine = PackingModel.tabRows(items: items, scope: .person(mara), name: { _ in "Mara" }, limit: 10)
        XCTAssertEqual(mine.groups.count, 1)
        let shared = PackingModel.tabRows(items: items, scope: .everyone, name: { _ in "Mara" }, limit: 10)
        XCTAssertEqual(shared.groups.map(\.title), ["Everyone"])
    }

    func testTabRowsCapCountsHiddenItems() {
        let items = (1...8).map { item("Item \($0)") }
        let rows = PackingModel.tabRows(items: items, scope: .all, name: { _ in nil }, limit: 5)
        XCTAssertEqual(rows.groups.flatMap(\.items).count, 5)
        XCTAssertEqual(rows.hidden, 3)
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
