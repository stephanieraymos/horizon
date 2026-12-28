import XCTest
@testable import Horizon

/// Wrap up, Today, tool tiles, Home's packing line and the day weather chip.
@MainActor
final class TripExtrasTests: XCTestCase {
    private var cal: Calendar { Calendar.current }
    private func day(_ d: Int, hour: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2027, month: 7, day: d, hour: hour))!
    }

    // MARK: phase and today

    func testPhaseIsByCivilDay() {
        XCTAssertEqual(TripPhase.of(depart: nil, return: nil, today: day(10)), .undated)
        XCTAssertEqual(TripPhase.of(depart: day(11), return: day(13), today: day(10, hour: 23)), .upcoming)
        XCTAssertEqual(TripPhase.of(depart: day(10), return: day(13), today: day(10)), .underWay)
        XCTAssertEqual(TripPhase.of(depart: day(8), return: day(10), today: day(10, hour: 23)), .underWay)
        XCTAssertEqual(TripPhase.of(depart: day(8), return: day(9), today: day(10)), .finished)
        XCTAssertEqual(TripPhase.of(depart: day(10), return: nil, today: day(10)), .underWay)
        XCTAssertEqual(TripPhase.of(depart: day(10), return: day(8), today: day(10)), .underWay)
    }

    func testTodayRowsAreOnlyTodays() {
        let a = ItineraryDay(tripID: UUID(), dayDate: day(10), activities: [ItineraryActivity(title: "Hike")])
        let b = ItineraryDay(tripID: a.tripID, dayDate: day(11), activities: [ItineraryActivity(title: "Swim")])
        let plans = ItineraryDisplay.plans(groups: ItineraryDisplay.timeline(days: [a, b]), reservations: [],
                                           tripStart: day(10), tripEnd: day(12))
        XCTAssertEqual(TripPhase.rows(on: day(11, hour: 15), in: plans).map(\.title), ["Swim"])
        XCTAssertTrue(TripPhase.rows(on: day(12), in: plans).isEmpty)
        XCTAssertTrue(TripPhase.rows(on: day(20), in: plans).isEmpty)
    }

    // MARK: wrap up

    func testWrapUpRowsAndTabs() {
        let rows = WrapUp.rows(todos: (1, 3), packing: (2, 5), spent: 420)
        XCTAssertEqual(rows.map(\.kind), [.todos, .packing, .spend])
        XCTAssertEqual(rows[0].title, "1 to-do is still open")
        XCTAssertEqual(rows[1].title, "2 items were never packed")
        XCTAssertEqual(rows.map(\.tab), [.pack, .pack, .money])
    }

    func testWrapUpOmitsUnknownAndEmpty() {
        XCTAssertTrue(WrapUp.rows(todos: nil, packing: nil, spent: nil).isEmpty)
        XCTAssertTrue(WrapUp.rows(todos: (0, 0), packing: (0, 0), spent: 0).isEmpty)
        XCTAssertEqual(WrapUp.rows(todos: (0, 2), packing: nil, spent: nil).map(\.title), ["All to-dos done"])
    }

    // MARK: tiles

    private func tile(_ tool: TripTool, _ input: TripToolInput) -> TripToolTile? {
        TripToolTile.build(input).first { $0.tool == tool }
    }

    func testUnknownCountIsNotZero() {
        let input = TripToolInput(isTravel: true)
        for tile in TripToolTile.build(input) {
            XCTAssertNil(tile.value, tile.tool.rawValue)
            XCTAssertFalse(tile.isEmpty, tile.tool.rawValue)
        }
    }

    func testKnownZeroReadsAdd() {
        var input = TripToolInput(isTravel: true)
        input.bookings = 0
        input.packing = PackingCount(packed: 0, total: 0)
        input.todos = (0, 0)
        input.money = (0, 0)
        input.hasNotes = false
        input.photos = 0
        input.weather = .missing
        input.people = 0
        let tiles = TripToolTile.build(input)
        XCTAssertEqual(tiles.count, TripTool.allCases.count)
        XCTAssertTrue(tiles.allSatisfy { $0.isEmpty && $0.value == "Add" })
    }

    func testCountsAndPackingOnlyForTravel() {
        var input = TripToolInput(isTravel: true)
        input.bookings = 2
        input.packing = PackingCount(packed: 6, total: 14)
        input.todos = (3, 4)
        input.money = (486, 5)
        XCTAssertEqual(tile(.bookings, input)?.value, "2 booked")
        XCTAssertEqual(tile(.packing, input)?.value, "6 of 14 packed")
        XCTAssertEqual(tile(.todos, input)?.value, "3 left")
        XCTAssertEqual(tile(.money, input)?.value, "\(TripFormat.money(486) ?? "") spent")
        input.isTravel = false
        XCTAssertNil(tile(.packing, input))
    }

    func testHeroPackingText() {
        XCTAssertEqual(PackingCount(packed: 1, total: 3).heroText, "1 of 3 packed")
        XCTAssertNil(PackingCount(packed: 0, total: 0).heroText)
    }

    // MARK: day weather

    private let tahoe = WeatherTarget(name: "Tahoe", query: "Tahoe")

    private func cache(fetched: Date, target: WeatherTarget? = nil, depart: Date? = nil) -> WeatherCache {
        let window = OverviewModel.weatherWindow(depart: depart ?? day(10), return: day(11), now: fetched,
                                                 windowDays: WeatherService.forecastWindowDays)
        let key = (target ?? tahoe).cacheKey(start: window.start, end: window.end)
        return WeatherCache(key: key, resolvedName: "x", fetchedAt: fetched, from: [
            DailyWeather(date: day(10), tempMax: 70, tempMin: 50, precipProbability: nil, code: 0),
            DailyWeather(date: day(11), tempMax: 71, tempMin: 51, precipProbability: nil, code: 3),
        ])
    }

    private func weather(_ date: Date, _ cache: WeatherCache?, now: Date,
                         target: WeatherTarget? = nil, depart: Date? = nil) -> DailyWeather? {
        DayWeather.day(for: date, cache: cache, target: target ?? tahoe,
                       depart: depart ?? day(10), return: day(11), now: now)
    }

    func testDayWeather() {
        let now = day(10, hour: 9)
        XCTAssertEqual(weather(day(11), cache(fetched: day(10, hour: 8)), now: now)?.tempMax, 71)
        XCTAssertNil(weather(day(12), cache(fetched: day(10, hour: 8)), now: now), "not covered")
        XCTAssertNil(weather(day(11), nil, now: now))
        XCTAssertNil(weather(day(11), cache(fetched: day(8)), now: now), "stale forecast")
        XCTAssertNil(weather(day(10), cache(fetched: day(8)), now: day(12)), "old forecast of a past day")
        XCTAssertNotNil(weather(day(10), cache(fetched: day(20)), now: day(25)), "history")
    }

    func testDayWeatherIgnoresAnotherDestinationOrDates() {
        let cached = cache(fetched: day(10, hour: 8))
        let now = day(10, hour: 9)
        XCTAssertNil(weather(day(11), cached, now: now, target: WeatherTarget(name: "Maui", query: "Maui")))
        XCTAssertNil(weather(day(11), cached, now: now, depart: day(11)), "dates moved")
        XCTAssertNil(DayWeather.day(for: day(11), cache: cached, target: nil, depart: day(10), return: day(11), now: now))
    }

    func testDayWeatherSurvivesMidnight() {
        XCTAssertNotNil(weather(day(11), cache(fetched: day(10, hour: 20)), now: day(11, hour: 8)))
    }

}
