import XCTest
import os
import Supabase
@testable import Horizon

/// Shared / Each person / one person: the pure rules, the row's JSON, and the store's writes with and
/// without the new columns on the server. Requests are answered by `RequestStub`.
@MainActor
final class PackingLineTests: XCTestCase {
    private let trip = UUID(), family = UUID()
    private let mara = UUID(), dev = UUID(), kid = UUID()
    private var shown: [String] = []
    private var originalPresenter: (@MainActor @Sendable (String) -> Void)?

    override func setUp() async throws {
        originalPresenter = ActionErrors.shared.presenter
        ActionErrors.shared.presenter = { [weak self] in self?.shown.append($0) }
    }

    override func tearDown() async throws {
        RequestStub.handler = nil
        if let originalPresenter { ActionErrors.shared.presenter = originalPresenter }
        ActionErrors.shared.clear()
        shown = []
    }

    private func item(_ name: String, who: UUID? = nil, checked: Bool = false, quantity: Int = 1,
                      group: UUID? = nil) -> PackingItem {
        PackingItem(tripID: trip, memberID: who, item: name, checked: checked, quantity: quantity, packGroup: group)
    }

    private func member(_ id: UUID, _ name: String, _ role: String = "admin") throws -> FamilyMember {
        let json = #"{"id":"\#(id)","family_id":"\#(family)","name":"\#(name)","role":"\#(role)","created_at":0}"#
        return try JSONDecoder().decode(FamilyMember.self, from: Data(json.utf8))
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    // MARK: JSON

    func testRowAlwaysSendsQuantityAndGroupAndNeverTheStamp() throws {
        var row = item("Socks", who: mara)
        row.checkedBy = kid; row.checkedAt = Date()
        let json = try object(row)
        XCTAssertEqual(json["quantity"] as? Int, 1)
        XCTAssertTrue(json["pack_group"] is NSNull)
        XCTAssertNil(json["checked_by"])
        XCTAssertNil(json["checked_at"])
        let old = try object(OriginalPackingRow(row: row))
        XCTAssertEqual(Set(old.keys), ["id", "trip_id", "member_id", "item", "checked", "auto_suggested"])
    }

    func testRowsWithoutTheNewColumnsDecode() throws {
        let json = #"{"id":"\#(UUID())","trip_id":"\#(trip)","member_id":null,"item":"Tent","checked":true}"#
        let row = try JSONDecoder().decode(PackingItem.self, from: Data(json.utf8))
        XCTAssertEqual(row.quantity, 1)
        XCTAssertNil(row.packGroup)
        XCTAssertNil(row.checkedBy)
        let t = try JSONDecoder().decode(PackingTemplateItem.self,
                                         from: Data(#"{"id":"\#(UUID())","template_id":"\#(trip)","item":"Tent"}"#.utf8))
        XCTAssertEqual(t.scope, .each)
        XCTAssertEqual(t.quantity, 1)
    }

    // MARK: Lines

    func testEachBuildsOneLinkedRowPerTravellerAndNoneForNobody() {
        let people = (0..<5).map { _ in UUID() }
        let rows = PackingModel.newRows(tripID: trip, item: " Outfits ", category: nil, quantity: 1,
                                        for: .each(people + [people[0]]))
        XCTAssertEqual(rows.map(\.memberID), people)
        XCTAssertEqual(Set(rows.map(\.packGroup)).count, 1)
        XCTAssertNotNil(rows[0].packGroup)
        XCTAssertEqual(rows[0].item, "Outfits")
        XCTAssertTrue(PackingModel.newRows(tripID: trip, item: "x", category: nil, quantity: 1, for: .each([])).isEmpty)
        let shared = PackingModel.newRows(tripID: trip, item: "Tent", category: "", quantity: 400, for: .shared)
        XCTAssertEqual(shared.count, 1)
        XCTAssertNil(shared[0].memberID)
        XCTAssertNil(shared[0].category)
        XCTAssertEqual(shared[0].quantity, 99)
    }

    func testStrictTravellersNeverFallBackToTheFamily() throws {
        let members = [try member(mara, "Mara"), try member(dev, "Dev")]
        let nobody = Trip(familyID: family, name: "T", travelers: ["Someone else"])
        XCTAssertTrue(PackingModel.strictTravelers(of: nobody, among: members).isEmpty)
        XCTAssertEqual(PackingModel.travelers(of: nobody, among: members).count, 2)
        let one = Trip(familyID: family, name: "T", travelers: ["mara"])
        XCTAssertEqual(PackingModel.strictTravelers(of: one, among: members).map(\.id), [mara])
    }

    func testLinesAndTotals() {
        let g = UUID()
        let items = [item("Hat", who: mara, checked: true, group: g), item("Tent"), item("Hat", who: dev, group: g),
                     item("Inhaler", who: kid)]
        let lines = PackingModel.lines(items)
        XCTAssertEqual(lines.map(\.name), ["Hat", "Tent", "Inhaler"])
        XCTAssertEqual(lines.map(\.kind), [.each, .shared, .one(kid)])
        XCTAssertEqual(lines[0].counts, PackingModel.Counts(packed: 1, total: 2))
        XCTAssertEqual(lines[0].audience, .each([mara, dev]))
        XCTAssertEqual(PackingModel.counts(items), PackingModel.Counts(packed: 1, total: 4))
        XCTAssertEqual(PackingModel.lineIDs(containing: [items[0].id], in: items), [items[0].id, items[2].id])
    }

    func testRenamingOrReassigningOneCopyLeavesTheLine() {
        let old = item("Hat", who: mara, group: UUID())
        var moved = old; moved.memberID = dev
        XCTAssertNil(PackingModel.detachedIfChanged(moved, from: old).packGroup)
        var renamed = old; renamed.item = "Cap"
        XCTAssertNil(PackingModel.detachedIfChanged(renamed, from: old).packGroup)
        var filed = old; filed.category = "Clothes"; filed.quantity = 3
        XCTAssertEqual(PackingModel.detachedIfChanged(filed, from: old), filed)
    }

    func testSettingALineLikeTheServer() {
        let shared = item("Sunscreen", checked: true)
        let other = item("Tent")
        let each = PackingModel.settingLine(ids: [shared.id], item: "Sunscreen", category: nil, quantity: 1,
                                            for: .each([mara, dev]), in: [shared, other], tripID: trip)
        XCTAssertEqual(each.count, 3)
        XCTAssertTrue(each.allSatisfy { !$0.checked }, "Shared to Each starts unticked")
        XCTAssertTrue(each.contains { $0.id == shared.id })
        var ticked = each
        ticked[ticked.firstIndex { $0.memberID == dev }!].checked = true
        let fewer = PackingModel.settingLine(ids: [shared.id], item: "Lotion", category: nil, quantity: 2,
                                             for: .each([dev, kid]), in: ticked, tripID: trip)
        XCTAssertEqual(fewer.filter { $0.item == "Lotion" }.map(\.checked), [true, false])
        XCTAssertEqual(fewer.count, 3)
        let back = PackingModel.settingLine(ids: fewer.filter { $0.item == "Lotion" }.map(\.id), item: "Lotion",
                                            category: nil, quantity: 1, for: .shared, in: fewer, tripID: trip)
        XCTAssertEqual(back.count, 2)
        XCTAssertTrue(back.contains { $0.item == "Lotion" && $0.memberID == nil && $0.checked && $0.packGroup == nil })
    }

    func testMergeCandidatesIgnoreLinesAndOneOwner() {
        let g = UUID()
        let items = [item("Sunscreen", who: mara), item("sunscreen ", who: dev), item("Hat", who: mara, group: g),
                     item("Hat", who: dev, group: g), item("Socks", who: mara), item("Socks", who: mara), item("Tent")]
        let found = PackingModel.mergeCandidates(items)
        XCTAssertEqual(found.map(\.name), ["Sunscreen"])
        XCTAssertEqual(found[0].items.count, 2)
    }

    func testNewTravellersAreThoseOnNoLine() {
        let g = UUID()
        XCTAssertEqual(PackingModel.newTravellers(items: [item("Hat", who: mara, group: g)], travelers: [mara, dev]), [dev])
        XCTAssertEqual(PackingModel.newTravellers(items: [item("Hat", who: mara)], travelers: [mara, dev]), [])
    }

    func testChildTicksAreTheirsOnlyNewestFirst() throws {
        let members = [try member(mara, "Mara"), try member(kid, "Kid", "child"), try member(dev, "Dev", "child")]
        func ticked(_ n: String, by: UUID?, at: TimeInterval, checked: Bool = true) -> PackingItem {
            PackingItem(tripID: trip, memberID: kid, item: n, checked: checked, checkedBy: by,
                        checkedAt: Date(timeIntervalSince1970: at))
        }
        let ticks = PackingModel.childTicks(items: [ticked("Old", by: kid, at: 1), ticked("New", by: kid, at: 9),
                                                    ticked("Hers", by: mara, at: 5), ticked("Off", by: kid, at: 7, checked: false)],
                                            members: members)
        XCTAssertEqual(ticks.map(\.child.id), [kid])
        XCTAssertEqual(ticks[0].items.map(\.item), ["New", "Old"])
    }

    func testACopyIsNeverHandedToSomeoneElseAndItsCategoryMovesTheLine() {
        let g = UUID()
        let mine = item("Hat", who: mara, group: g), theirs = item("Hat", who: dev, group: g), tent = item("Tent")
        let all = [mine, theirs, tent]
        XCTAssertEqual(PackingModel.move(mine, member: .set(dev), category: .keep, in: all), .refused)
        XCTAssertEqual(PackingModel.move(mine, member: .set(nil), category: .set("Clothes"), in: all), .refused)
        XCTAssertEqual(PackingModel.move(mine, member: .set(mara), category: .keep, in: all), .none)
        XCTAssertEqual(PackingModel.move(theirs, member: .keep, category: .set("Clothes"), in: all),
                       .line([theirs.id, mine.id], category: "Clothes"))
        var moved = tent; moved.memberID = mara
        XCTAssertEqual(PackingModel.move(tent, member: .set(mara), category: .keep, in: all), .row(moved))
    }

    func testAJoiningTravellerGetsALinkedCopyOfEachLine() {
        let g = UUID(), h = UUID()
        let items = [item("Hat", who: mara, quantity: 2, group: g), item("Boots", who: mara, group: h),
                     item("Boots", who: dev, group: h), item("Tent")]
        let rows = PackingModel.joiningRows(dev, in: items, tripID: trip)
        XCTAssertEqual(rows.map(\.item), ["Hat"])
        XCTAssertEqual(rows[0].packGroup, g)
        XCTAssertEqual(rows[0].quantity, 2)
        XCTAssertFalse(rows[0].checked)
    }

    // MARK: Templates and duplicates

    func testApplyingATemplateTwiceAddsNothingTheSecondTime() {
        let template = [PackingTemplateItem(templateID: UUID(), item: "Tent", scope: .shared),
                        PackingTemplateItem(templateID: UUID(), item: "Outfits", quantity: 4)]
        let first = PackingModel.templateRows(template, for: [mara, dev], existing: [], tripID: trip)
        XCTAssertEqual(first.count, 3)
        XCTAssertEqual(Set(first.filter { $0.item == "Outfits" }.map(\.packGroup)).count, 1)
        XCTAssertEqual(first.last?.quantity, 4)
        XCTAssertTrue(PackingModel.templateRows(template, for: [mara, dev], existing: first, tripID: trip).isEmpty)
        let late = PackingModel.templateRows(template, for: [mara, dev, kid], existing: first, tripID: trip)
        XCTAssertEqual(late.map(\.memberID), [kid])
        XCTAssertEqual(late[0].packGroup, first.last?.packGroup, "joins the line that is there")
        XCTAssertEqual(PackingModel.templateRows(template, for: [], existing: [], tripID: trip).map(\.item), ["Tent"])
    }

    func testSavingATemplateKeepsScopeAndQuantity() {
        let g = UUID()
        let rows = PackingModel.templateItems(from: [item("Tent"), item("Hat", who: mara, quantity: 2, group: g),
                                                     item("hat", who: dev, quantity: 2, group: g), item("Inhaler", who: kid)],
                                              templateID: UUID())
        XCTAssertEqual(rows.map(\.item), ["Tent", "Hat", "Inhaler"])
        XCTAssertEqual(rows.map(\.scope), [.shared, .each, .each])
        XCTAssertEqual(rows.map(\.quantity), [1, 2, 1])
        XCTAssertEqual(rows.map(\.sort), [0, 1, 2])
    }

    func testDuplicatingATripRelinksEachLine() {
        let g = UUID(), h = UUID(), newTrip = UUID()
        let copy = PackingModel.duplicated([item("Hat", who: mara, checked: true, quantity: 2, group: g),
                                            item("Hat", who: dev, group: g), item("Bag", who: mara, group: h), item("Tent")],
                                           to: newTrip)
        XCTAssertTrue(copy.allSatisfy { $0.tripID == newTrip && !$0.checked })
        XCTAssertEqual(copy[0].packGroup, copy[1].packGroup)
        XCTAssertNotEqual(copy[0].packGroup, copy[2].packGroup)
        XCTAssertTrue(Set(copy.compactMap(\.packGroup)).isDisjoint(with: [g, h]))
        XCTAssertNil(copy[3].packGroup)
        XCTAssertEqual(copy[0].quantity, 2)
    }

    // MARK: Store writes

    private nonisolated static let unknownColumn =
        #"{"code":"PGRST204","message":"Could not find the 'pack_group' column of 'fam_trip_packing' in the schema cache"}"#
    private nonisolated static let unknownFunction =
        #"{"code":"PGRST202","message":"Could not find the function in the schema cache"}"#

    /// The request's JSON (URLSession hands a stub the body as a stream).
    private nonisolated static func body(_ request: URLRequest) -> String {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = stream.read(&buffer, maxLength: buffer.count)
            guard n > 0 else { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// A server without the migration.
    private func answerLikeTheOldServer() {
        RequestStub.handler = { request in
            if request.url?.path.contains("/rpc/") == true { return (404, Self.unknownFunction) }
            let body = Self.body(request)
            return body.contains("pack_group") || body.contains("quantity") ? (400, Self.unknownColumn) : (201, "")
        }
    }

    func testBeforeTheMigrationSavesStillWork() async {
        let store = TripDetailStore(tripID: trip)
        answerLikeTheOldServer()
        let saved = await store.savePacking(item("Socks", who: mara))
        XCTAssertTrue(saved)
        let added = await store.addPackingLine(item: "Hat", category: nil, for: .each([mara, dev]))
        XCTAssertTrue(added)
        XCTAssertEqual(store.packing.count, 3)
        XCTAssertTrue(store.packing.allSatisfy { $0.packGroup == nil }, "the screen shows what was saved")
        XCTAssertTrue(shown.isEmpty, "\(shown)")
    }

    func testBeforeTheMigrationAQuantityIsRefusedNotDropped() async {
        let store = TripDetailStore(tripID: trip)
        answerLikeTheOldServer()
        let saved = await store.addPackingLine(item: "Hat", category: nil, quantity: 3, for: .shared)
        XCTAssertFalse(saved)
        XCTAssertTrue(store.packing.isEmpty)
        XCTAssertEqual(shown.count, 1)
    }

    func testBeforeTheMigrationALineEditSaysSo() async {
        let store = TripDetailStore(tripID: trip)
        let row = item("Hat")
        store.packing = [row]
        answerLikeTheOldServer()
        let saved = await store.setPackingLine(ids: [row.id], item: "Hat", category: nil, quantity: 1, for: .each([mara]))
        XCTAssertFalse(saved)
        XCTAssertEqual(store.packing, [row])
        XCTAssertTrue(shown.first?.contains("isn't available yet") ?? false, "\(shown)")
    }

    /// The row on screen says unticked; Oliver ticked it since. Saving a new name must not untick it.
    func testSavingAStaleRowNeverSendsTheTickOrTheLink() async throws {
        let store = TripDetailStore(tripID: trip)
        let stale = item("Hat", who: kid, checked: false, group: UUID())
        store.packing = [stale]
        let sent = OSAllocatedUnfairLock(initialState: [(String, String)]())
        let g = try XCTUnwrap(stale.packGroup)
        let answer = #"[{"id":"\#(stale.id)","trip_id":"\#(trip)","member_id":"\#(kid)","item":"Hat","checked":true,"auto_suggested":false,"category":"Clothes","quantity":2,"pack_group":"\#(g)","checked_by":"\#(kid)"}]"#
        RequestStub.handler = { request in
            sent.withLock { $0.append((request.httpMethod ?? "", Self.body(request))) }
            return (200, answer)
        }
        var edited = stale
        edited.category = "Clothes"; edited.quantity = 2
        let saved = await store.savePacking(edited)
        XCTAssertTrue(saved, "\(shown)")
        let requests = sent.withLock { $0 }
        XCTAssertEqual(requests.map(\.0), ["PATCH"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(requests[0].1.utf8)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["category", "quantity"])
        XCTAssertTrue(store.packing[0].checked, "the tick on the server is shown")
        XCTAssertEqual(store.packing[0].checkedBy, kid)

        // Nothing changed: nothing is sent.
        let same = await store.savePacking(store.packing[0])
        XCTAssertTrue(same)
        XCTAssertEqual(sent.withLock { $0.count }, 1)
    }

    /// An editor opened before a reload sends only what she changed in it.
    func testAnEditIsComparedWithTheRowItOpenedOn() throws {
        let opened = item("Hat", who: mara)
        var edited = opened; edited.memberID = nil
        let json = try object(PackingPatch(from: opened, to: edited))
        XCTAssertEqual(Set(json.keys), ["member_id"])
        XCTAssertTrue(json["member_id"] is NSNull)
        var current = opened; current.item = "Cap"; current.checked = true
        let result = PackingPatch(from: opened, to: edited).applied(to: current)
        XCTAssertEqual(result.item, "Cap")
        XCTAssertNil(result.memberID)
        XCTAssertTrue(result.checked)
    }

    func testMovingAnItemToOtherSendsANull() async throws {
        let store = TripDetailStore(tripID: trip)
        let row = PackingItem(tripID: trip, memberID: mara, item: "Hat", category: "Clothes")
        store.packing = [row]
        let sent = OSAllocatedUnfairLock(initialState: "")
        let answer = #"[{"id":"\#(row.id)","trip_id":"\#(trip)","member_id":"\#(mara)","item":"Hat","checked":false,"category":null}]"#
        RequestStub.handler = { request in
            sent.withLock { $0 = Self.body(request) }
            return (200, answer)
        }
        var moved = row; moved.category = nil
        let saved = await store.savePacking(moved)
        XCTAssertTrue(saved, "\(shown)")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sent.withLock { $0 }.utf8)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["category"])
        XCTAssertTrue(body["category"] is NSNull)
        XCTAssertNil(store.packing[0].category)
    }

    func testARefusedSaveChangesNothing() async {
        let store = TripDetailStore(tripID: trip)
        let row = item("Hat", who: mara)
        store.packing = [row]
        RequestStub.handler = { _ in (200, "[]") }
        var renamed = row; renamed.item = "Cap"
        let saved = await store.savePacking(renamed)
        XCTAssertFalse(saved)
        XCTAssertEqual(store.packing, [row])
        XCTAssertEqual(shown.count, 1)
    }

    func testALineEditSendsEveryParameterAndTakesTheServersRows() async {
        let store = TripDetailStore(tripID: trip)
        let g = UUID()
        let mine = item("Hat", who: mara, group: g), theirs = item("Hat", who: dev, group: g), tent = item("Tent")
        store.packing = [mine, theirs, tent]
        let sent = OSAllocatedUnfairLock(initialState: "")
        let answer = #"[{"id":"\#(mine.id)","trip_id":"\#(trip)","member_id":null,"item":"Cap","checked":true,"auto_suggested":false,"category":null,"quantity":1,"pack_group":null,"checked_by":"\#(kid)","checked_at":"2026-12-27T10:00:00.123456+00:00"}]"#
        RequestStub.handler = { request in
            sent.withLock { $0 = Self.body(request) }
            return (200, answer)
        }
        let saved = await store.setPackingLine(ids: [mine.id], item: "Cap", category: nil, quantity: 1, for: .shared)
        XCTAssertTrue(saved, "\(shown)")
        XCTAssertEqual(store.packing.map(\.item), ["Tent", "Cap"], "both copies are replaced")
        XCTAssertEqual(store.packing.last?.checkedBy, kid)
        XCTAssertNotNil(store.packing.last?.checkedAt)
        let body = sent.withLock { $0 }
        for key in ["p_ids", "p_scope", "p_members", "p_item", "p_category", "p_quantity"] {
            XCTAssertTrue(body.contains(key), "missing \(key) in \(body)")
        }
        for id in [mine.id, theirs.id] {
            XCTAssertTrue(body.uppercased().contains(id.uuidString), "every copy of the line is sent: \(body)")
        }
        XCTAssertFalse(body.uppercased().contains(tent.id.uuidString))
    }

    func testDeletingALineFallsBackBeforeTheMigration() async {
        let store = TripDetailStore(tripID: trip)
        let a = item("Hat", who: mara), b = item("Hat", who: dev)
        store.packing = [a, b]
        RequestStub.handler = { request in
            request.url?.path.contains("/rpc/") == true ? (404, Self.unknownFunction) : (200, #"[{"id":"\#(a.id)"}]"#)
        }
        let deleted = await store.deletePackingLine(ids: [a.id, b.id])
        XCTAssertTrue(deleted)
        XCTAssertTrue(store.packing.isEmpty)
    }

    func testAToggleGoesThroughTheServerFunctionAndRollsBackWhenRefused() async {
        let store = TripDetailStore(tripID: trip)
        let row = PackingItem(tripID: trip, memberID: kid, item: "Hat", checked: true, checkedBy: kid, checkedAt: Date())
        store.packing = [row]
        let paths = OSAllocatedUnfairLock(initialState: [String]())
        RequestStub.handler = { request in
            paths.withLock { $0.append(request.url?.lastPathComponent ?? "") }
            return (200, "{}")
        }
        await store.togglePacking(row)
        XCTAssertEqual(paths.withLock { $0 }, ["fam_carousel_set_packing_checked"])
        XCTAssertFalse(store.packing[0].checked)
        XCTAssertNil(store.packing[0].checkedBy, "his mark goes at once")

        store.packing = [row]
        RequestStub.handler = { _ in (403, #"{"code":"42501","message":"no"}"#) }
        await store.togglePacking(row)
        XCTAssertEqual(store.packing, [row])
        XCTAssertEqual(shown.count, 1)
    }

    func testARepeatingTaskFallsBackToTheRowItself() async {
        let store = TripDetailStore(tripID: trip)
        let row = item("Pills", who: kid)
        store.packing = [row]
        RequestStub.handler = { request in
            request.httpMethod == "POST" ? (400, #"{"code":"P0001","message":"recurring_task"}"#)
                                         : (200, #"[{"id":"\#(row.id)"}]"#)
        }
        await store.togglePacking(row)
        XCTAssertTrue(store.packing[0].checked)
        XCTAssertTrue(shown.isEmpty, "\(shown)")
    }

    /// A booking's address or an activity's place is not a store.
    func testLinkedExpensesNeverCarryAnAddressAsTheStore() async {
        let store = TripDetailStore(tripID: trip)
        let bodies = OSAllocatedUnfairLock(initialState: [String]())
        RequestStub.handler = { request in
            if request.httpMethod == "POST" { bodies.withLock { $0.append(Self.body(request)) } }
            return (200, #"[{"id":"\#(UUID())"}]"#)
        }
        var booking = Reservation(familyID: family, tripID: trip, type: .lodging)
        booking.address = "1 TEST Street"; booking.costCents = 5000
        await store.syncReservationExpense(booking, log: true, payer: nil)
        var activity = ItineraryActivity(title: "Museum")
        activity.locationName = "2 TEST Avenue"; activity.costCents = 2000
        await store.syncActivityExpense(activity, onDate: Date(), payer: nil)
        let sent = bodies.withLock { $0 }.filter { $0.contains("amount") }
        XCTAssertEqual(sent.count, 2, "\(sent)")
        XCTAssertFalse(sent.contains { $0.contains("purchased_from") || $0.contains("TEST") }, "\(sent)")
    }
}
