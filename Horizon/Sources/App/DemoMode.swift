#if DEBUG
import Foundation
import AppShellKit

/// Debug builds only: launch with `-HorizonDemo` to skip sign-in and fill the
/// stores with sample data, so screens past the auth gate can be screenshotted
/// on a simulator. A session can't sign in on her behalf, and until this existed
/// nothing in Horizon past sign-in had ever been seen rendering in a session.
///
/// The whole file is `#if DEBUG`, as are its call sites, so a TestFlight build
/// has no demo path at all. While active, `TripsStore`, `EventsStore` and
/// `FamilyStore` treat `load()` as a no-op — signed out, a load returns zero rows
/// and would wipe the sample data the moment any view refreshed.
enum DemoMode {
    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains("-HorizonDemo") }

    /// The seeded plans whose detail differs: "Sunday at the lake" (one day, nearly empty) and
    /// "Yosemite" (finished, with things left over). Ids are new each launch, so kept at seed.
    @MainActor private static var oneDayTripID: UUID?
    @MainActor private static var finishedTripID: UUID?
    /// "Tahoe weekend", where Alex joined after the list was made.
    @MainActor private static var tahoeTripID: UUID?
    /// The seeded people by name, for packing rows.
    @MainActor private static var people: [String: UUID] = [:]

    /// `-HorizonDemoRole child`: the packing-only app as Oliver, on one trip; `child-trips`: on several.
    enum ChildRole: String { case child, childTrips = "child-trips" }
    static func parseChildRole(_ args: [String]) -> ChildRole? {
        value(after: "-HorizonDemoRole", in: args).flatMap { ChildRole(rawValue: $0.lowercased()) }
    }
    static var childRole: ChildRole? { parseChildRole(ProcessInfo.processInfo.arguments) }

    @MainActor
    static func seedTemplates(_ store: PackingTemplatesStore, family: FamilyStore) {
        guard let familyID = family.familyID else { return }
        let beach = PackingTemplate(familyID: familyID, name: "Beach", icon: "sun.max")
        store.replaceForDemo([beach], items: [
            PackingTemplateItem(templateID: beach.id, item: "Beach umbrella", category: "Gear", sort: 0, scope: .shared),
            PackingTemplateItem(templateID: beach.id, item: "Towels", category: "Gear", sort: 1, quantity: 2),
            PackingTemplateItem(templateID: beach.id, item: "Sun hat", category: "Clothes", sort: 2),
        ])
    }

    /// What `fam_horizon_my_packing*` would answer Oliver, from the same rows the full app shows.
    @MainActor
    static func seedMyPacking(_ store: MyPackingStore, trips: TripsStore) {
        guard let role = childRole, state != .empty else { store.replaceForDemo([], items: [:]); return }
        let me = people["Oliver"]
        var rows: [MyPackingTrip] = [], items: [UUID: [MyPackingItem]] = [:]
        for t in trips.trips where t.kind.isTravel && !t.isPast && t.departDate != nil {
            guard role == .childTrips || (t.travelers ?? []).contains("Oliver") else { continue }
            let packing = (detailSnapshot(tripID: t.id).packing ?? []).map { p in
                MyPackingItem(id: p.id, item: p.item, category: p.category, icon: trips.icon(forCategory: p.category),
                              quantity: p.quantity, memberID: p.memberID,
                              memberName: people.first { $0.value == p.memberID }?.key, memberAvatar: nil,
                              checked: p.checked, isMine: p.memberID != nil && p.memberID == me)
            }
            guard !packing.isEmpty else { continue }
            items[t.id] = packing
            rows.append(MyPackingTrip(id: t.id, name: t.name, departDate: t.departDate, returnDate: t.returnDate,
                                      coverPhotoURL: t.coverPhotoURL, mineTotal: 0, minePacked: 0))
        }
        store.replaceForDemo(rows, items: items)
    }

    /// Alex's passport runs out within six months of Maui and Tahoe, so the passport check shows.
    @MainActor
    static func seedTravelers(_ store: TravelerProfilesStore, family: FamilyStore) {
        guard let alex = family.members.first(where: { $0.name == "Alex" }) else { return }
        let expiry = Calendar.current.date(byAdding: .day, value: 90, to: Date())
        store.replaceForDemo([TravelerProfile(familyID: alex.familyID, memberID: alex.id,
                                              passportNumber: "DEMO0000", passportExpiry: expiry)])
    }

    /// `-HorizonDemoState loading|failed|empty`: which load state the screens should show.
    enum State: String, Equatable { case loading, failed, empty }

    /// The trip-page tabs a route can name (`TripPageTab` mirrors them).
    enum TripTab: String, Equatable, CaseIterable { case overview, itinerary, pack, money, files }

    /// `-HorizonDemoRoute home|trip:<name>[:overview|itinerary|pack|money|files]`.
    enum Route: Equatable {
        case home
        case trip(name: String, tab: TripTab?)
    }

    /// The value after `flag`, or nil when the flag is absent or last.
    private static func value(after flag: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    static func parseState(_ args: [String]) -> State? {
        value(after: "-HorizonDemoState", in: args).flatMap { State(rawValue: $0.lowercased()) }
    }

    static func parseRoute(_ args: [String]) -> Route? {
        guard let raw = value(after: "-HorizonDemoRoute", in: args) else { return nil }
        if raw.lowercased() == "home" { return .home }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts[0].lowercased() == "trip" else { return nil }
        // A trip name has no colon, so the tab (if any) is the last part and only counts when it is a known tab.
        if parts.count >= 3 {
            guard let tab = TripTab(rawValue: parts[parts.count - 1].lowercased()) else { return nil }
            let name = parts[1..<(parts.count - 1)].joined(separator: ":")
            return name.isEmpty ? nil : .trip(name: name, tab: tab)
        }
        return parts[1].isEmpty ? nil : .trip(name: parts[1], tab: nil)
    }

    static var state: State? { parseState(ProcessInfo.processInfo.arguments) }
    static var route: Route? { parseRoute(ProcessInfo.processInfo.arguments) }

    /// The trip a `trip:<name>` route names: exact name first, then prefix, ignoring case.
    static func trip(named name: String, in trips: [Trip]) -> Trip? {
        let n = name.lowercased()
        return trips.first { $0.name.lowercased() == n } ?? trips.first { $0.name.lowercased().hasPrefix(n) }
    }

    /// Opens what the route names, so a screenshot needs no taps. The tab part selects the trip
    /// page's tab through `ShellContinuity` (T1).
    @MainActor
    static func applyRoute(trips: TripsStore, continuity: ShellContinuity) {
        guard case .trip(let name, let tab)? = route, let trip = trip(named: name, in: trips.trips) else { return }
        if let tab, let pageTab = TripPageTab(rawValue: tab.rawValue) {
            continuity.setTripTab(pageTab, for: trip.id)
        }
        continuity.pushes[.home] = .trip(trip)
    }

    /// `-HorizonDemoState`: `empty` shows no plans or countdowns; `loading` and `failed` are read
    /// by the screens that gain those states (`DemoMode.state`); loading also marks trips unloaded.
    @MainActor
    static func applyState(trips: TripsStore, events: EventsStore, dates: DateNightsStore? = nil) {
        switch state {
        case .empty?:
            trips.trips = []
            events.replaceForDemo([])
            dates?.replaceForDemo([])
        case .loading?:
            trips.hasLoaded = false
        case .failed?, nil:
            break
        }
    }

    @MainActor
    static func seed(family: FamilyStore, trips: TripsStore, events: EventsStore, tripMode: TripModeStore,
                     tripSetup: TripSetupStore) {
        let familyID = UUID(uuidString: "00000000-0000-0000-0000-00000000F001")!
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: today)! }
        func born(nextBirthdayIn n: Int, turning age: Int) -> Date {
            cal.date(byAdding: .year, value: -age, to: day(n))!
        }

        let me = FamilyMember(familyID: familyID, userID: UUID(), name: "Stephanie", role: .admin,
                              birthday: born(nextBirthdayIn: 62, turning: 34))
        family.currentMember = me
        family.members = [
            me,
            FamilyMember(familyID: familyID, name: "Alex", role: .admin,
                         birthday: born(nextBirthdayIn: 4, turning: 35)),
            FamilyMember(familyID: familyID, name: "Oliver", role: .child,
                         birthday: born(nextBirthdayIn: 19, turning: 10)),
            FamilyMember(familyID: familyID, name: "Grandma Jo", role: .none,
                         birthday: born(nextBirthdayIn: 45, turning: 72), householdType: "extended"),
        ]

        people = Dictionary(uniqueKeysWithValues: family.members.map { ($0.name, $0.id) })
        trips.packingCategories = [("Clothes", "tshirt"), ("Gear", "backpack"), ("Health", "cross.case"), ("Tech", "bolt")]
            .enumerated().map { PackingCategoryItem(familyID: familyID, name: $1.0, icon: $1.1, sort: $0) }

        var maui = Trip(familyID: familyID, name: "Maui", kind: .trip, destination: "Kaanapali, Maui",
                        departDate: day(12), returnDate: day(19),
                        travelers: ["Stephanie", "Alex", "Oliver"],
                        // A cover so the Change / Reframe pills render. It won't load
                        // signed out; the pills only need the URL to be set.
                        coverPhotoURL: "demo/maui.jpg", status: .booked)
        // Notes as Carousel writes them (a linked run, a block Horizon can't
        // edit), so Return on a linked line and the unsaved-changes guard can be
        // tried without signing in.
        maui.notesContent = try? JSONDecoder().decode([ContentBlock].self, from: Data("""
            [{"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4F01","type":"text","text":"Ask about the club level soon","runs":[{"text":"Ask about ","bold":true},\
            {"text":"the club level","link":"https://example.com"},{"text":" soon"}]},
            {"id":"6F1C2E2A-1B7E-4B2B-9C3E-0A1B2C3D4F02","type":"callout","emoji":"💡","text":"Deposit due Friday"}]
            """.utf8))
        // A cached forecast for the trip under way, under the key the weather card looks for, so
        // the Today card and day headers have chips without a request.
        let dayKey = DateFormatter()
        dayKey.locale = Locale(identifier: "en_US_POSIX")
        dayKey.dateFormat = "yyyy-MM-dd"
        let tahoeWeather = WeatherCache(
            key: "south lake tahoe|\(dayKey.string(from: today))|\(dayKey.string(from: day(2)))",
            resolvedName: "South Lake Tahoe", fetchedAt: Date(),
            from: (0...2).map { DailyWeather(date: day($0), tempMax: Double(74 - $0 * 3), tempMin: 48,
                                             precipProbability: nil, code: $0 == 2 ? 3 : 0) })

        trips.trips = [
            maui,
            {
                var t = Trip(familyID: familyID, name: "Tahoe weekend", kind: .trip, destination: "South Lake Tahoe",
                             departDate: day(-1), returnDate: day(2),
                             // She is on this one: Trip Mode (horizon#22) reads it through the real rule.
                             travelers: ["Stephanie", "Alex"], status: .inProgress)
                t.weatherCache = tahoeWeather
                return t
            }(),
            Trip(familyID: familyID, name: "Disneyland", kind: .trip, destination: "Anaheim",
                 departDate: day(38), returnDate: day(41), status: .planning),
            {
                // A festival she drives home from each night: 4 days, not 3 nights.
                var fest = Trip(familyID: familyID, name: "Aftershock", kind: .trip,
                                destination: "Discovery Park",
                                departDate: day(18), returnDate: day(21), status: .planning)
                fest.overnight = false
                return fest
            }(),
            Trip(familyID: familyID, name: "Oliver's 10th birthday party", kind: .party,
                 destination: "Backyard", departDate: day(9), travelers: ["Oliver"], status: .booked),
            Trip(familyID: familyID, name: "Omakase night", kind: .dinner,
                 destination: "Kusakabe", departDate: day(6), status: .booked),
            Trip(familyID: familyID, name: "Yosemite", kind: .trip, destination: "Yosemite Valley",
                 departDate: day(-40), returnDate: day(-37), status: .done),
            Trip(familyID: familyID, name: "Japan", kind: .trip, destination: "Tokyo"),
            // A one-day plan with no children (single date, nobody else listed).
            Trip(familyID: familyID, name: "Sunday at the lake", kind: .gathering, destination: "Folsom Lake",
                 departDate: day(5), status: .booked),
        ]

        oneDayTripID = trips.trips.first { $0.name == "Sunday at the lake" }?.id
        tahoeTripID = trips.trips.first { $0.name == "Tahoe weekend" }?.id
        finishedTripID = trips.trips.first { $0.name == "Yosemite" }?.id

        // Trip Mode waits on trips, family and its own store; seeded data is loaded data.
        trips.hasLoaded = true
        family.markLoadedForDemo()
        tripMode.seedForDemo()
        // A fake setup ledger for the Tahoe weekend (she is on it): 4 vacation days, 3 habits x 4 days.
        if let tahoe = trips.trips.first(where: { $0.name == "Tahoe weekend" }) {
            let todayKey = TripModeDay.key(for: today)
            let days = (-1...2).compactMap { TripModeDay.adding($0, to: todayKey) }
            var rows = days.map { TripSetupLedgerRow(tripID: tahoe.id.uuidString, target: "spect_vacation", outcome: "created", day: $0) }
            for habit in 1...3 {
                rows += days.map { TripSetupLedgerRow(tripID: tahoe.id.uuidString, target: "orbit_habit_skip", outcome: "created",
                                                      day: $0, habitID: "demo-habit-\(habit)") }
            }
            tripSetup.seedForDemo(rows)
        }

        events.replaceForDemo([
            FamilyEvent(id: UUID(), familyID: familyID, title: "Our anniversary",
                        eventType: FamilyEventType.anniversary.rawValue,
                        eventDate: cal.date(byAdding: .year, value: -12, to: day(27))!,
                        isAnnual: true, emoji: "💍"),
            FamilyEvent(id: UUID(), familyID: familyID, title: "Halloween",
                        eventType: FamilyEventType.holiday.rawValue,
                        eventDate: cal.date(from: DateComponents(year: 2000, month: 10, day: 31))!,
                        isAnnual: true, emoji: "🎃"),
            FamilyEvent(id: UUID(), familyID: familyID, title: "Half marathon",
                        eventType: FamilyEventType.milestone.rawValue, eventDate: day(53),
                        eventTime: "07:30:00",
                        description: "Bib pickup the day before. Corral C.", emoji: "🏃‍♀️"),
            FamilyEvent(id: UUID(), familyID: familyID, title: "Last day of school",
                        eventType: FamilyEventType.other.rawValue, eventDate: day(160)),
            // The trip-linked row syncCountdown writes for Maui. It must NOT show a
            // second time — that duplicate is one of the bugs this screen fixes.
            FamilyEvent(id: UUID(), familyID: familyID, title: "Maui",
                        eventType: FamilyEventType.vacation.rawValue, eventDate: day(12),
                        emoji: "✈️", tripID: maui.id),
        ])
    }

    /// What Countdowns and Dates show for `-HorizonDemoState loading|failed`; `empty` needs no override
    /// (the stores are emptied). nil = show what the stores say.
    static var forcedLoadState: LoadState? {
        switch state {
        case .loading?: .loading
        case .failed?:  .failed("Couldn't load. Check your connection and try again.")
        case .empty?, nil: nil
        }
    }

    /// Home's seeded bookings, so each plan's detail snapshot holds the same rows (same ids):
    /// Home's booking Edit looks the booking up on the plan.
    @MainActor private static var homeReservations: [Reservation] = []

    /// Reservations for Home's agenda: a few across the seeded plans (Maui, Omakase night, Tahoe).
    /// `loading` / `failed` / `empty` leave the store as the state asks (empty: none).
    @MainActor
    static func seedDashboard(_ dashboard: DashboardStore, trips: TripsStore) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func at(_ days: Int, hour: Int) -> Date {
            cal.date(byAdding: .hour, value: hour, to: cal.date(byAdding: .day, value: days, to: today)!)!
        }
        func trip(_ name: String) -> Trip? { trips.trips.first { $0.name == name } }
        var rows: [Reservation] = []
        if let t = trip("Maui") {
            rows.append(Reservation(familyID: t.familyID, tripID: t.id, type: .flight, title: "Flight to OGG",
                                    startAt: at(12, hour: 7)))
            rows.append(Reservation(familyID: t.familyID, tripID: t.id, type: .lodging, title: "Kaanapali Beach Hotel",
                                    startAt: at(12, hour: 15)))
        }
        if let t = trip("Omakase night") {
            rows.append(Reservation(familyID: t.familyID, tripID: t.id, type: .dining, title: "Kusakabe, 7:30",
                                    startAt: at(6, hour: 19)))
        }
        if let t = trip("Tahoe weekend") {
            rows.append(Reservation(familyID: t.familyID, tripID: t.id, type: .activity, title: "Kayak rental",
                                    startAt: at(0, hour: 23)))
        }
        // Open to-dos for Home's "Do next": one overdue, one soon, one without a due date.
        var todos: [TripTodo] = []
        if let t = trip("Maui") {
            todos.append(TripTodo(tripID: t.id, familyID: t.familyID, title: "Book the luau",
                                  dueDate: cal.date(byAdding: .day, value: -1, to: today), sort: 0))
            todos.append(TripTodo(tripID: t.id, familyID: t.familyID, title: "Renew passports",
                                  dueDate: cal.date(byAdding: .day, value: 4, to: today), sort: 1))
            todos.append(TripTodo(tripID: t.id, familyID: t.familyID, title: "Arrange the pet sitter", sort: 2))
        }
        if let t = trip("Tahoe weekend") {
            todos.append(TripTodo(tripID: t.id, familyID: t.familyID, title: "Pack the kayak gear",
                                  dueDate: cal.date(byAdding: .day, value: 1, to: today), sort: 0))
        }
        if state == .empty { rows = []; todos = [] }
        homeReservations = rows
        dashboard.replaceForDemo(rows, todos: todos)
        for t in trips.trips {
            dashboard.notePacking(PackingCount.of(detailSnapshot(tripID: t.id).packing ?? []), for: t.id)
        }
    }

    /// Date nights for the Dates tab: an upcoming one with a photo and who's going, an idea, a memory.
    /// Built by decoding row JSON, so the model's Popcorn-owned `with_person_ids` needs no setter.
    @MainActor
    static func seedDates(_ dates: DateNightsStore, family: FamilyStore) {
        let familyID = family.members.first?.familyID ?? UUID(uuidString: "00000000-0000-0000-0000-00000000F001")!
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let iso = ISO8601DateFormatter()
        func at(_ days: Int, hour: Int) -> String {
            let d = cal.date(byAdding: .hour, value: hour, to: cal.date(byAdding: .day, value: days, to: today)!)!
            return iso.string(from: d)
        }
        let going = family.members.prefix(2).map { "\"\($0.id.uuidString)\"" }.joined(separator: ",")
        let now = iso.string(from: Date())
        func row(_ title: String, category: String, idea: Bool, when: String?, extra: String = "") -> String {
            let scheduled = when.map { "\"scheduled_at\":\"\($0)\"," } ?? ""
            return "{\"id\":\"\(UUID().uuidString)\",\"family_id\":\"\(familyID.uuidString)\",\"title\":\"\(title)\","
                + "\"category\":\"\(category)\",\"idea_only\":\(idea),\(scheduled)\(extra)"
                + "\"created_at\":\"\(now)\",\"updated_at\":\"\(now)\"}"
        }
        let json = "[" + [
            row("Sushi at Mikuni", category: "Dinner", idea: false, when: at(9, hour: 19),
                extra: "\"photo_url\":\"demo/date-night.jpg\",\"with_person_ids\":[\(going)],"),
            row("Stargazing at the lake", category: "Adventure", idea: true, when: nil),
            row("Pottery class", category: "Activity", idea: false, when: at(-20, hour: 18), extra: "\"rating\":4,"),
        ].joined(separator: ",") + "]"
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        dates.replaceForDemo((try? decoder.decode([DateNight].self, from: Data(json.utf8))) ?? [])
    }

    /// What a trip's detail store shows in demo mode, in memory only: reservations and
    /// itinerary stops with real addresses (so the trip map has pins to geocode) and
    /// image documents (so Memories has a grid; the tiles stay placeholders, since
    /// signed out there is no storage to load them from). Writes change only the store's arrays.
    @MainActor
    static func detailSnapshot(tripID: UUID) -> TripDetailStore.LoadSnapshot {
        let familyID = UUID(uuidString: "00000000-0000-0000-0000-00000000F001")!
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        // Ids derived from the trip, so a reload keeps the same rows (and the same dismissals).
        func stable(_ n: UInt8) -> UUID { var u = tripID.uuid; u.15 ^= n; return UUID(uuid: u) }
        func pack(_ n: UInt8, _ item: String, _ checked: Bool) -> PackingItem {
            PackingItem(id: stable(n), tripID: tripID, memberID: nil, item: item, checked: checked)
        }
        /// One item for each person, linked; `ticked` names who has packed theirs (Oliver ticks his own).
        func each(_ n: UInt8, _ item: String, _ category: String, quantity: Int = 1, _ names: [String],
                  ticked: [String] = []) -> [PackingItem] {
            names.enumerated().map { i, name in
                let done = ticked.contains(name)
                return PackingItem(id: stable(n + UInt8(i)), tripID: tripID, memberID: people[name], item: item,
                                   checked: done, category: category, quantity: quantity, packGroup: stable(n + 10),
                                   checkedBy: done ? people[name] : nil,
                                   checkedAt: done ? cal.date(byAdding: .minute, value: -Int(n), to: Date()) : nil)
            }
        }
        func own(_ n: UInt8, _ item: String, _ category: String, _ name: String, checked: Bool = false) -> PackingItem {
            PackingItem(id: stable(n), tripID: tripID, memberID: people[name], item: item, checked: checked, category: category,
                        checkedBy: checked ? people[name] : nil, checkedAt: checked ? Date().addingTimeInterval(-86_400) : nil)
        }
        func shared(_ n: UInt8, _ item: String, _ category: String?, quantity: Int = 1, checked: Bool = false) -> PackingItem {
            PackingItem(id: stable(n), tripID: tripID, memberID: nil, item: item, checked: checked, category: category,
                        quantity: quantity)
        }
        // One day: tickets only, so the other tools are offered under "Add to this plan".
        if tripID == oneDayTripID {
            let tickets = Reservation(id: stable(41), familyID: familyID, tripID: tripID, type: .event,
                                      title: "Boat rental", startAt: cal.date(byAdding: .day, value: 5, to: today))
            return TripDetailStore.LoadSnapshot(
                reservations: [tickets], itinerary: [], packing: [], documents: [], todos: [],
                tripPlaces: [], links: [], expenses: ([], []), bankMarks: [], pairDismissals: [])
        }
        // Finished: an open to-do, unpacked items and some spend for the Wrap up card.
        if tripID == finishedTripID {
            let back = cal.date(byAdding: .day, value: -40, to: today)!
            return TripDetailStore.LoadSnapshot(
                reservations: [], itinerary: [],
                packing: [pack(51, "Tent", true), pack(52, "Headlamp", true), pack(53, "Bear canister", false),
                          pack(54, "Camp chairs", false)],
                documents: [],
                todos: [TripTodo(id: stable(55), tripID: tripID, familyID: familyID, title: "Freeze water bottles", sort: 0),
                        TripTodo(id: stable(56), tripID: tripID, familyID: familyID, title: "Book the shuttle",
                                 done: true, sort: 1)],
                tripPlaces: [], links: [],
                expenses: ([Expense(id: stable(57), tripID: tripID, category: "Lodging", description: "Cabin",
                                    amount: 420, spentOn: back)], []),
                bankMarks: [], pairDismissals: [])
        }
        let reservations0 = [
            Reservation(id: stable(21), familyID: familyID, tripID: tripID, type: .lodging, title: "Lakeside Inn",
                        startAt: today, address: "4081 Lake Tahoe Blvd, South Lake Tahoe, CA", sort: 0),
            Reservation(id: stable(22), familyID: familyID, tripID: tripID, type: .dining, title: "Dinner at the pier",
                        startAt: cal.date(byAdding: .hour, value: 19, to: today),
                        address: "1 Ski Run Blvd, South Lake Tahoe, CA", sort: 1),
        ]
        // Two sibling lodging bookings (same type, place and times), and a hand-typed "Check-in"
        // at the booking's time (the dedupe cases of the redesign's booking cards).
        let checkIn = cal.date(byAdding: .hour, value: 15, to: today)
        let checkOut = cal.date(byAdding: .hour, value: 11, to: cal.date(byAdding: .day, value: 3, to: today)!)
        let siblings = (0..<2).map { i in
            Reservation(id: stable(UInt8(23 + i)), familyID: familyID, tripID: tripID, type: .lodging,
                        title: "Harbor View Suites",
                        startAt: checkIn, endAt: checkOut, address: "500 Harbor Way, South Lake Tahoe, CA",
                        notes: "Room \(i + 1)", sort: 2 + i)
        }
        let reservations = reservations0 + siblings + homeReservations.filter { $0.tripID == tripID }
        // The booking sync's own check-in rows for the two sibling suites (reservation ids), so the
        // hand-typed "Check-in" below is a visible duplicate to hide and the siblings fold to one line.
        let syncedCheckIns = siblings.map { r in
            ItineraryActivity(time: "3:00 PM", title: "Check-in: \(r.title)", locationName: r.address,
                              reservationID: r.id)
        }
        let itinerary = (0..<2).map { offset in
            ItineraryDay(tripID: tripID, dayDate: cal.date(byAdding: .day, value: offset, to: today)!,
                         activities: (offset == 0 ? syncedCheckIns : []) + [
                ItineraryActivity(time: "09:00", title: offset == 0 ? "Emerald Bay hike" : "Heavenly gondola",
                                  locationName: offset == 0 ? "Emerald Bay State Park, CA" : "Heavenly Village, CA"),
                ItineraryActivity(time: "13:00", title: "Lunch", locationName: nil),
                // Meal rows: a named meal, and one that repeats yesterday's.
                ItineraryActivity(time: "08:00", title: "Breakfast: Black Bear Diner", locationName: nil,
                                  notes: offset == 1 ? "Same as yesterday" : nil),
                // Typed by hand at the booking's own time.
                ItineraryActivity(time: "15:00", title: "Check-in", locationName: nil),
            ])
        }
        let photos = (1...9).map { i in
            TripDocument(familyID: familyID, tripID: tripID, kind: .other,
                         storagePath: "demo/memory-\(i).jpg", contentType: "image/jpeg",
                         title: "Photo \(i)")
        }
        // Money: one expense covered by a bank link ($50 typed, 5240 cents charged), one
        // uncovered, one with an exclude link (typed amount stays), one bank-only charge, and
        // a coffee the dedupe rule folds into its bank charge ("matched to bank").
        let me = UUID(uuidString: "00000000-0000-0000-0000-00000000A001")!
        let covered = Expense(id: stable(1), tripID: tripID, category: "Food", description: "Dinner at the pier",
                              amount: 50, spentOn: today)
        let uncovered = Expense(id: stable(2), tripID: tripID, category: "Activities", description: "Gondola tickets",
                                amount: 30, spentOn: today)
        let excluded = Expense(id: stable(3), tripID: tripID, category: "Transport", description: "Parking",
                               amount: 20, spentOn: today)
        let coffee = Expense(id: stable(4), tripID: tripID, category: "Food", description: "Blue Bottle coffee",
                             amount: 12, spentOn: today)
        func txn(_ days: Int) -> String { dateOnlyString(from: cal.date(byAdding: .day, value: days, to: today)!) }
        let bankLinks = [
            TripTxnLink(id: stable(11), tripID: tripID, personID: me, bankTxnID: stable(31), mode: .include, expenseID: covered.id,
                        cents: 5240, txnDate: txn(0), merchant: "Pier Grill", shared: true),
            TripTxnLink(id: stable(12), tripID: tripID, personID: me, bankTxnID: stable(32), mode: .exclude, expenseID: excluded.id,
                        cents: 2000, txnDate: txn(0), merchant: "City Parking"),
            TripTxnLink(id: stable(13), tripID: tripID, personID: me, bankTxnID: stable(33), mode: .include, expenseID: nil,
                        cents: 1500, txnDate: txn(0), merchant: "Shell Gas Station"),
            TripTxnLink(id: stable(14), tripID: tripID, personID: me, bankTxnID: stable(34), mode: .include, expenseID: nil,
                        cents: 1200, txnDate: txn(1), merchant: "BLUE BOTTLE COFFEE #12"),
        ]
        // To-dos with due dates: one overdue, one soon, one without.
        let todos = [
            TripTodo(tripID: tripID, familyID: familyID, title: "Book Saturday dinner",
                     dueDate: cal.date(byAdding: .day, value: -1, to: today), sort: 0),
            TripTodo(tripID: tripID, familyID: familyID, title: "Print park tickets",
                     dueDate: cal.date(byAdding: .day, value: 3, to: today), sort: 1),
            TripTodo(tripID: tripID, familyID: familyID, title: "Charge the camera", sort: 2),
        ]
        // Packing: every kind of line, two ticked by Oliver himself, and a name typed separately for two
        // people (the tidy card). On Tahoe Alex has none of the Each person items yet (the join card).
        var packing = [shared(61, "Sunscreen", "Health", quantity: 2, checked: true), shared(62, "First-aid kit", "Health"),
                       shared(63, "Life jackets", "Gear", quantity: 3), own(64, "Camera", "Tech", "Stephanie")]
        if tripID == tahoeTripID {
            packing += each(100, "Outfits", "Clothes", quantity: 3, ["Stephanie"], ticked: ["Stephanie"])
                + each(120, "Hiking boots", "Gear", ["Stephanie"])
        } else {
            let all = ["Stephanie", "Alex", "Oliver"]
            packing += each(100, "Outfits", "Clothes", quantity: 4, all, ticked: ["Stephanie", "Oliver"])
                + each(120, "Swimsuit", "Clothes", all, ticked: ["Alex"])
                + each(140, "Water bottle", "Gear", all)
                + [own(65, "Inhaler", "Health", "Oliver", checked: true), own(66, "Stuffed bear", "Gear", "Oliver"),
                   own(67, "Phone charger", "Tech", "Stephanie"), own(68, "Phone charger", "Tech", "Alex")]
        }
        return TripDetailStore.LoadSnapshot(
            reservations: reservations, itinerary: itinerary,
            packing: packing,
            documents: photos,
            todos: todos, tripPlaces: [], links: [], expenses: ([covered, uncovered, excluded, coffee], []),
            bankMarks: bankLinks, pairDismissals: [])
    }
}

extension FamilyMember {
    /// Demo data only — the real rows decode from `fam_family_members`.
    init(familyID: UUID, userID: UUID? = nil, name: String, role: FamilyRole,
         birthday: Date? = nil, householdType: String? = "household") {
        self.id = UUID()
        self.familyID = familyID
        self.userID = userID
        self.name = name
        self.role = role
        self.avatarURL = nil
        self.birthday = birthday
        self.householdType = householdType
        self.createdAt = Date()
    }
}

extension DemoMode {
    /// `-HorizonDemo -HorizonDraftReview`: opens the paste sheet on its AI review
    /// screen with sample drafts (horizon#17), with no network and no writes.
    static var showsDraftReview: Bool {
        isActive && ProcessInfo.processInfo.arguments.contains("-HorizonDraftReview")
    }

    static func draftReviewStub(familyID: UUID, tripID: UUID, departs: Date?) -> ReservationDraftReview {
        let day = departs.map(dateOnlyString(from:)) ?? "2027-03-22"
        let back = departs.flatMap { Calendar.current.date(byAdding: .day, value: 7, to: $0) }
            .map(dateOnlyString(from:)) ?? "2027-03-29"
        var review = ReservationDraftReview(drafts: [
            ReservationDraft(type: .flight, title: "UA 1158 SFO to OGG", confirmationNumber: "K7XQ2M",
                             startDate: day, startTime: "08:05", endDate: day, endTime: "11:40",
                             details: ["airline": "United", "flight_number": "UA 1158",
                                       "depart_airport": "SFO", "arrive_airport": "OGG"]),
            ReservationDraft(type: .lodging, title: "Kaanapali Beach Hotel", confirmationNumber: "88412907",
                             startDate: day, endDate: back,
                             address: "2525 Kaanapali Pkwy, Lahaina, HI 96761"),
            ReservationDraft(type: .car, title: "Hertz", startDate: day, startTime: "12:30",
                             details: ["company": "Hertz", "pickup": "OGG"]),
        ], familyID: familyID, tripID: tripID)
        review.items[0].isConfirmed = true
        return review
    }
}
#endif
