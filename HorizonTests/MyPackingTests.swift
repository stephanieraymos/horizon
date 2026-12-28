import XCTest
import os
@testable import Horizon

/// The packing-only screen: its rows, its sections, and ticks that go back when refused.
@MainActor
final class MyPackingTests: XCTestCase {
    private let trip = UUID(), me = UUID(), other = UUID()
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

    private func row(_ name: String, who: UUID?, whoName: String? = nil, checked: Bool = false) -> String {
        let member = who.map { "\"\($0)\"" } ?? "null", label = whoName.map { "\"\($0)\"" } ?? "null"
        return "{\"id\":\"\(UUID())\",\"item\":\"\(name)\",\"category\":null,\"icon\":null,\"quantity\":1,\"pack_group\":null,"
            + "\"member_id\":\(member),\"member_name\":\(label),\"member_avatar\":null,\"checked\":\(checked),"
            + "\"is_mine\":\(who == me),\"ticked_by_me\":false}"
    }

    private func loaded() async -> MyPackingStore {
        let store = MyPackingStore()
        let trips = "[{\"id\":\"\(trip)\",\"name\":\"Lake\",\"depart_date\":\"2027-07-01\",\"return_date\":null,\"cover_photo_url\":null,"
            + "\"cover_focus_x\":0.5,\"cover_focus_y\":0.5,\"total\":4,\"packed\":1,\"mine_total\":2,\"mine_packed\":1}]"
        let items = "[" + [row("Tent", who: nil), row("Socks", who: me, whoName: "Kid"), row("Book", who: me, whoName: "Kid", checked: true),
                           row("Keys", who: other, whoName: "Dev")].joined(separator: ",") + "]"
        RequestStub.handler = { request in
            (200, request.url?.lastPathComponent == "fam_horizon_my_packing_trips" ? trips : items)
        }
        await store.loadTrips()
        await store.loadItems(trip)
        return store
    }

    func testLoadsAndGroupsYoursThenSharedThenPeople() async {
        let store = await loaded()
        XCTAssertNil(store.failure)
        XCTAssertEqual(store.trips.map(\.name), ["Lake"])
        XCTAssertNotNil(store.trips.first?.departDate)
        let sections = MyPackingSection.build(store.itemsByTrip[trip] ?? [])
        XCTAssertEqual(sections.map(\.kind), [.mine, .shared, .person(name: "Dev", avatarURL: nil)])
        XCTAssertEqual(sections.first?.items.map(\.item), ["Book", "Socks"])
    }

    func testATickGoesToTheServerAndMovesTheCount() async throws {
        let store = await loaded()
        let socks = try XCTUnwrap(store.itemsByTrip[trip]?.first { $0.item == "Socks" })
        let paths = OSAllocatedUnfairLock(initialState: [String]())
        RequestStub.handler = { request in
            paths.withLock { $0.append(request.url?.lastPathComponent ?? "") }
            return (200, "{}")
        }
        await store.toggle(socks, in: trip)
        XCTAssertEqual(paths.withLock { $0 }, ["fam_horizon_packing_tick"])
        XCTAssertEqual(store.trips.first?.minePacked, 2)
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testARefusedTickGoesBack() async throws {
        let store = await loaded()
        let before = store.itemsByTrip[trip]
        let socks = try XCTUnwrap(before?.first { $0.item == "Socks" })
        RequestStub.handler = { _ in (403, #"{"code":"42501","message":"not_your_item"}"#) }
        await store.toggle(socks, in: trip)
        XCTAssertEqual(store.itemsByTrip[trip], before)
        XCTAssertEqual(store.trips.first?.minePacked, 1)
        XCTAssertEqual(shown.count, 1)
    }

    func testSomebodyElsesItemIsNeverSent() async throws {
        let store = await loaded()
        let sent = OSAllocatedUnfairLock(initialState: 0)
        RequestStub.handler = { _ in sent.withLock { $0 += 1 }; return (200, "{}") }
        for name in ["Tent", "Keys"] {
            await store.toggle(try XCTUnwrap(store.itemsByTrip[trip]?.first { $0.item == name }), in: trip)
        }
        XCTAssertEqual(sent.withLock { $0 }, 0)
    }

    func testAFailedReloadKeepsTheList() async {
        let store = await loaded()
        RequestStub.handler = { _ in (500, "{}") }
        await store.loadItems(trip, joining: false)
        XCTAssertEqual(store.itemsByTrip[trip]?.count, 4)
        XCTAssertNotNil(store.failure)
    }
}
