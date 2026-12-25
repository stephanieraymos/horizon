import Foundation
import Observation
import Supabase

/// Loads and persists trips + destinations from the shared `fam_trips` /
/// `fam_destinations` tables. RLS scopes every query to the caller's family.
@Observable
@MainActor
final class TripsStore {
    var trips: [Trip] = []
    var destinations: [Destination] = []
    var places: [Place] = []
    var packingCategories: [PackingCategoryItem] = []
    var shoppingStores: [ShoppingStore] = []
    var isLoading = false
    /// False until a load SUCCEEDS — lets views show a spinner instead of an
    /// empty ("No trips yet") state before data has arrived. Never stamped by a
    /// failed load (horizon#2); `loadError` tells a view to stop spinning.
    var hasLoaded = false
    var errorMessage: String?
    /// The last load's failure, cleared by the next success. Kept apart from
    /// `errorMessage`, which the mutations also write.
    var loadError: String?
    /// The error behind `loadError`, for RootView's 42501 recovery.
    @ObservationIgnored private(set) var lastLoadFailure: Error?

    @ObservationIgnored private let flight = LoadFlight("load.trips")
    @ObservationIgnored private var freshness = LoadFreshness()

    // MARK: Load

    /// Loads only when the last SUCCESSFUL load is older than `maxAge` (the
    /// launch and tab-appear paths; a sidebar tap remounts the tab).
    func refreshIfStale(maxAge: TimeInterval = 60) async {
        guard !freshness.isFresh(maxAge: maxAge) else { return }
        await load()
    }

    /// Single-flight: a caller that arrives while a load runs joins it
    /// (`joining: false` — pull-to-refresh — always sends). Publishes only on
    /// success and only if no account change happened during the await.
    func load(joining: Bool = true) async {
        #if DEBUG
        guard !DemoMode.isActive else { return }
        #endif
        try? await flight.run(joining: joining) { [weak self] in
            await self?.performLoad()
        }
    }

    private func performLoad() async {
        let epoch = LoadEpoch.current
        isLoading = true
        defer { isLoading = false }
        // Independent tables — fetch concurrently instead of one-after-another.
        async let tripsR = fetchTrips()
        async let destinationsR: [Destination]? = fetchList("fam_destinations", order: "name")
        async let placesR: [Place]? = fetchList("fam_places", order: "name")
        async let categoriesR: [PackingCategoryItem]? = fetchList("fam_packing_categories", order: "sort")
        async let storesR: [ShoppingStore]? = fetchList("fam_shopping_stores", order: "name")
        let t = await tripsR
        let d = await destinationsR, p = await placesR, c = await categoriesR, s = await storesR
        // A sign-out / account change during the await: drop the old account's rows.
        guard LoadFlight.isCurrent(epoch) else { return }
        // Assign only on success so a transient error (e.g. pull-to-refresh
        // offline, or a 42501 on an anon token) doesn't wipe loaded data.
        switch t {
        case .failure(let error):
            if ActionErrors.isCancellation(error) { return }
            lastLoadFailure = error
            loadError = error.localizedDescription
            return
        case .success(let rows):
            trips = rows
        }
        if let d { destinations = d }
        if let p { places = p }
        if let c { packingCategories = c }
        if let s { shoppingStores = s }
        lastLoadFailure = nil
        loadError = nil
        hasLoaded = true
        freshness.markLoaded()
    }

    /// Sign-out or a different account: nothing of the old account survives,
    /// including unsaved trip-note drafts (horizon#2, horizon#12).
    func resetForAccountChange() {
        flight.cancel()
        freshness.reset()
        trips = []; destinations = []; places = []; packingCategories = []; shoppingStores = []
        isLoading = false
        hasLoaded = false
        errorMessage = nil
        loadError = nil
        lastLoadFailure = nil
        notesDrafts = TripNotesDrafts()
    }

    /// A user action failed: keep `errorMessage` (TripDetailView reads it) and
    /// say so on screen instead of looking saved (horizon#2).
    private func failed(_ action: String, _ error: Error) {
        errorMessage = error.localizedDescription
        ActionErrors.shared.report(action, error)
    }

    private func refused(_ message: String) {
        errorMessage = message
        ActionErrors.shared.report(message)
    }

    /// Trips ordered by depart date; surfaces its error (the primary table).
    private func fetchTrips() async -> Result<[Trip], Error> {
        do {
            let rows: [Trip] = try await supabase.from("fam_trips").select()
                .order("depart_date", ascending: true, nullsFirst: false)
                .limit(Self.rowLimit).execute().value
            return .success(rows)
        } catch { return .failure(error) }
    }

    /// Bound on every list query: PostgREST silently caps an unbounded select at
    /// ~1000 rows, so name the bound instead of inheriting it.
    static let rowLimit = 1000

    /// A supplementary table — errors are non-fatal (nil keeps existing data).
    private func fetchList<T: Decodable>(_ table: String, order: String) async -> [T]? {
        do { return try await supabase.from(table).select().order(order).limit(Self.rowLimit).execute().value }
        catch { return nil }
    }

    @discardableResult
    func savePlace(_ place: Place) async -> Bool {
        do {
            try await supabase.from("fam_places").upsert(place).execute()
            flight.noteWrite()
            if let i = places.firstIndex(where: { $0.id == place.id }) { places[i] = place }
            else { places.append(place) }
            places.sort { $0.name < $1.name }
            return true
        } catch { failed("save the place", error); return false }
    }

    /// Trips that reference a place (by name match on destination, or a linked
    /// reservation/expense place — name match is the reliable cross-cut here).
    func trips(referencingPlace name: String) -> [Trip] {
        let n = name.lowercased()
        return trips.filter { ($0.destination?.lowercased().contains(n) ?? false) }
    }

    func icon(forCategory name: String?) -> String {
        guard let name else { return "shippingbox" }
        return packingCategories.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.icon ?? "shippingbox"
    }

    @discardableResult
    func createPackingCategory(familyID: UUID, name: String, icon: String) async -> PackingCategoryItem? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let existing = packingCategories.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing
        }
        do {
            let row: PackingCategoryItem = try await supabase.from("fam_packing_categories")
                .insert(PackingCategoryItem(familyID: familyID, name: trimmed, icon: icon,
                                            sort: packingCategories.count))
                .select().single().execute().value
            flight.noteWrite()
            packingCategories.append(row)
            return row
        } catch {
            failed("add the category", error)
            return nil
        }
    }

    /// Renames a category and/or changes its icon. A rename repoints every
    /// packing item that used the old name (RLS scopes the update to the family)
    /// so items stay grouped under the new name.
    @discardableResult
    func updatePackingCategory(_ category: PackingCategoryItem, name: String, icon: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        struct P: Encodable { let name: String; let icon: String }
        do {
            try await supabase.from("fam_packing_categories")
                .update(P(name: trimmed, icon: icon)).eq("id", value: category.id).execute()
            if trimmed != category.name {
                try await supabase.from("fam_trip_packing")
                    .update(["category": trimmed]).eq("category", value: category.name).execute()
                try await supabase.from("fam_packing_template_items")
                    .update(["category": trimmed]).eq("category", value: category.name).execute()
            }
            flight.noteWrite()
            if let i = packingCategories.firstIndex(where: { $0.id == category.id }) {
                packingCategories[i].name = trimmed; packingCategories[i].icon = icon
            }
            return true
        } catch { failed("update the category", error); return false }
    }

    func deletePackingCategory(_ category: PackingCategoryItem) async {
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_packing_categories").delete()
                .eq("id", value: category.id).select("id").execute().value
            try WrittenRows.require(rows)
            flight.noteWrite()
            packingCategories.removeAll { $0.id == category.id }
        } catch { failed("delete the category", error) }
    }

    func updatePackingCategoryIcon(_ category: PackingCategoryItem, icon: String) async {
        do {
            try await supabase.from("fam_packing_categories")
                .update(["icon": icon]).eq("id", value: category.id).execute()
            flight.noteWrite()
            if let i = packingCategories.firstIndex(where: { $0.id == category.id }) {
                packingCategories[i].icon = icon
            }
        } catch { failed("change the icon", error) }
    }

    // MARK: Shopping stores

    /// The managed store whose name matches `name` case-insensitively, if any.
    func store(named name: String?) -> ShoppingStore? {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return shoppingStores.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Creates a store (deduped case-insensitively), returning the existing or new
    /// row. The DB's unique (family_id, lower(name)) index is the backstop.
    @discardableResult
    func createShoppingStore(familyID: UUID, name: String) async -> ShoppingStore? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let existing = store(named: trimmed) { return existing }
        do {
            let row: ShoppingStore = try await supabase.from("fam_shopping_stores")
                .insert(ShoppingStore(familyID: familyID, name: trimmed))
                .select().single().execute().value
            flight.noteWrite()
            shoppingStores.append(row)
            shoppingStores.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return row
        } catch {
            // A concurrent insert may have raced us to the unique index — refetch.
            await load(joining: false)
            if let raced = store(named: trimmed) { return raced }
            failed("add the store", error)
            return nil
        }
    }

    /// Renames a store and repoints every shopping/expense item that used the old
    /// name, so items stay grouped and filterable under the new name.
    func renameShoppingStore(_ store: ShoppingStore, name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != store.name else { return }
        struct P: Encodable { let name: String }
        do {
            try await supabase.from("fam_shopping_stores")
                .update(P(name: trimmed)).eq("id", value: store.id).execute()
            // Items tagged with the old name. RLS lets a non-admin update only the
            // items she logged and skips everyone else's silently (2xx, no error), so
            // look for any still tagged with the old name afterwards (horizon#7).
            try await supabase.from("fam_trip_expenses")
                .update(["purchased_from": trimmed]).eq("purchased_from", value: store.name).execute()
            flight.noteWrite()
            if let i = shoppingStores.firstIndex(where: { $0.id == store.id }) {
                shoppingStores[i].name = trimmed
                shoppingStores.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
            struct IDRow: Decodable { let id: UUID }
            let left: [IDRow] = try await supabase.from("fam_trip_expenses")
                .select("id").eq("purchased_from", value: store.name).limit(1).execute().value
            if !left.isEmpty {
                ActionErrors.shared.report("Renamed the store, but items someone else added still say “\(store.name)”. Only a family admin can rename those.")
            }
        } catch { failed("rename the store", error) }
    }

    /// Deletes a store from the managed list. Items keep their `purchased_from`
    /// text (the store just stops appearing as a saved option).
    func deleteShoppingStore(_ store: ShoppingStore) async {
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_shopping_stores").delete()
                .eq("id", value: store.id).select("id").execute().value
            try WrittenRows.require(rows)
            flight.noteWrite()
            shoppingStores.removeAll { $0.id == store.id }
        } catch { failed("delete the store", error) }
    }

    /// Persists a picked location (name + address + maps URL) into the shared
    /// `fam_places` library, unless a same-named place already exists. Used when
    /// a date-night stop is chosen via LocationSearchSheet so it's reusable
    /// across dates and trips. Returns the existing or newly-created place.
    @discardableResult
    func saveIfNew(familyID: UUID, name: String, address: String?, mapsURL: String?,
                   category: String? = nil, latitude: Double? = nil, longitude: Double? = nil) async -> Place? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let existing = places.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            // Backfill address / coordinates / category on an existing bare place.
            if existing.address?.nilIfBlank == nil || existing.latitude == nil {
                var updated = existing
                updated.address = address?.nilIfBlank ?? existing.address
                updated.mapsURL = mapsURL?.nilIfBlank ?? existing.mapsURL
                updated.category = category?.nilIfBlank ?? existing.category
                updated.latitude = latitude ?? existing.latitude
                updated.longitude = longitude ?? existing.longitude
                await savePlace(updated)
                return updated
            }
            return existing
        }
        let place = Place(familyID: familyID, name: trimmed, category: category?.nilIfBlank,
                          address: address?.nilIfBlank, mapsURL: mapsURL?.nilIfBlank,
                          latitude: latitude, longitude: longitude)
        do {
            let row: Place = try await supabase.from("fam_places")
                .insert(place).select().single().execute().value
            flight.noteWrite()
            places.append(row); places.sort { $0.name < $1.name }
            return row
        } catch { failed("save the place", error); return nil }
    }

    /// Inserts a place and returns it (for inline "add new" in location pickers).
    @discardableResult
    func createPlace(familyID: UUID, name: String) async -> Place? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let existing = places.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing
        }
        do {
            let row: Place = try await supabase.from("fam_places")
                .insert(Place(familyID: familyID, name: trimmed)).select().single().execute().value
            flight.noteWrite()
            places.append(row); places.sort { $0.name < $1.name }
            return row
        } catch { failed("add the place", error); return nil }
    }


    // MARK: Derived collections

    var upcoming: [Trip] {
        trips.filter { $0.isUpcoming && !$0.archived }
            .sorted { ($0.departDate ?? .distantFuture) < ($1.departDate ?? .distantFuture) }
    }

    var past: [Trip] {
        trips.filter { $0.isPast && !$0.archived }
            .sorted { ($0.departDate ?? .distantPast) > ($1.departDate ?? .distantPast) }
    }

    var somedayTrips: [Trip] {
        trips.filter { $0.isSomeday && !$0.archived }.sorted { $0.name < $1.name }
    }

    var archivedTrips: [Trip] {
        trips.filter(\.archived)
            .sorted { ($0.departDate ?? .distantPast) > ($1.departDate ?? .distantPast) }
    }

    /// Marks a trip "not going" (or restores it). Persists just the flag.
    @discardableResult
    func setArchived(_ trip: Trip, _ archived: Bool) async -> Bool {
        struct P: Encodable { let archived: Bool }
        struct IDRow: Decodable { let id: UUID }
        do {
            // A filtered-out write is a silent success with no row (horizon#2).
            let rows: [IDRow] = try await supabase.from("fam_trips").update(P(archived: archived))
                .eq("id", value: trip.id).select("id").execute().value
            guard !rows.isEmpty else { refused("Couldn't update the plan. Only a family admin can change it."); return false }
            flight.noteWrite()
            if let i = trips.firstIndex(where: { $0.id == trip.id }) { trips[i].archived = archived }
            return true
        } catch { failed("update the plan", error); return false }
    }

    var wishlistDestinations: [Destination] {
        destinations.filter(\.isWishlist).sorted { $0.name < $1.name }
    }

    func destination(for trip: Trip) -> Destination? {
        guard let id = trip.destinationID else { return nil }
        return destinations.first { $0.id == id }
    }

    // MARK: Mutations

    @discardableResult
    func save(_ trip: Trip) async -> Bool {
        do {
            // Refused by RLS = 2xx with no rows, which must not look saved (horizon#36).
            let rows = try await tripWriteIO(trip)
            guard !rows.isEmpty else { refused("Only a family admin can change this plan."); return false }
            flight.noteWrite()
            await load(joining: false)
            return true
        } catch {
            failed("save the plan", error)
            return false
        }
    }

    /// The trip upsert, asking for the row back; swapped for a fake in tests.
    @ObservationIgnored var tripWriteIO: @MainActor @Sendable (Trip) async throws -> [WrittenRow] = { trip in
        try await supabase.from("fam_trips").upsert(trip).select("id").execute().value
    }

    /// Server access for the guarded notes save; swapped for a fake in tests.
    var notesIO: TripNotesIO = .live

    /// Unsaved trip-note edits that must survive the editor being torn down
    /// (horizon#12). Written on every keystroke, read only when the editor
    /// opens, so it is not observed: no view re-renders as she types.
    @ObservationIgnored var notesDrafts = TripNotesDrafts()

    /// Reads the notes and `updated_at` fresh from the server (the editor calls
    /// this on open, so it never edits a stale cached copy) and stores them on
    /// the trip. Throws when the row can't be read.
    func refreshTripNotes(tripID: UUID) async throws -> TripNotesServerCopy {
        #if DEBUG
        if DemoMode.isActive, let t = trips.first(where: { $0.id == tripID }) {
            return TripNotesServerCopy(notes: t.notesContent, unreadable: t.notesUnreadable, token: t.updatedAtToken ?? "demo")
        }
        #endif
        guard let copy = try await notesIO.read(tripID) else { throw TripNotesLoadError() }
        applyServerNotes(copy, to: tripID)
        return copy
    }

    private func applyServerNotes(_ copy: TripNotesServerCopy, to tripID: UUID) {
        guard let i = trips.firstIndex(where: { $0.id == tripID }) else { return }
        // A newer read than any flight already running: don't let one republish older notes.
        flight.noteWrite()
        trips[i].notesContent = copy.notes
        trips[i].notesUnreadable = copy.unreadable
        trips[i].updatedAtToken = copy.token
    }

    /// Saves just the rich-text notes column, so a full trip upsert can't clobber it.
    /// Carousel edits the same column, so the write is conditional on the
    /// `updated_at` this copy was loaded with (`token`). If the row moved:
    /// - only another column changed (server notes still equal `base`) → retry on
    ///   the new token;
    /// - the notes changed → `.conflict`, nothing written, so the editor keeps her text.
    /// With no base (empty or absent notes) the server copy is checked before the
    /// first write, and a column Horizon can't read is never written over.
    func saveTripNotes(tripID: UUID, blocks: [ContentBlock],
                       base: [ContentBlock]?, token: String?) async -> TripNotesSaveResult {
        // No block is ever written with text that differs from its runs (horizon#13).
        let blocks = blocks.map(BlockSmartEdit.reconciled)
        #if DEBUG
        if DemoMode.isActive {
            if let i = trips.firstIndex(where: { $0.id == tripID }) { trips[i].notesContent = blocks }
            return .saved(token: token)
        }
        #endif
        let refused = "Only a family admin can change this plan."
        var token = token
        var checkFirst = base == nil || token == nil
        do {
            for _ in 0..<3 {
                var missedWrite = false
                if !checkFirst, let current = token {
                    if let newToken = try await notesIO.write(tripID, blocks, current) {
                        flight.noteWrite()
                        if let i = trips.firstIndex(where: { $0.id == tripID }) {
                            trips[i].notesContent = blocks
                            trips[i].notesUnreadable = false
                            trips[i].updatedAtToken = newToken
                        }
                        return .saved(token: newToken)
                    }
                    // No row came back: the row moved since load, or RLS refused it.
                    missedWrite = true
                }
                checkFirst = false
                guard let server = try await notesIO.read(tripID) else {
                    errorMessage = refused
                    return .failed(refused)
                }
                if server.unreadable {
                    applyServerNotes(server, to: tripID)
                    errorMessage = TripNotesSync.unreadableMessage
                    return .failed(TripNotesSync.unreadableMessage)
                }
                if !TripNotesSync.sameNotes(server.notes, base) {
                    applyServerNotes(server, to: tripID)
                    return .conflict(theirs: server.notes ?? [], token: server.token)
                }
                if missedWrite, server.token == token {
                    // Same version and still no row back: not allowed to write.
                    errorMessage = refused
                    return .failed(refused)
                }
                token = server.token
            }
            let busy = "These notes are being changed elsewhere right now. Try saving again."
            errorMessage = busy
            return .failed(busy)
        } catch {
            errorMessage = error.localizedDescription
            return .failed(error.localizedDescription)
        }
    }

    /// Uploads a cover photo and links it to the trip (stores the storage path).
    /// A fresh filename per upload changes cover_photo_url so cached images don't
    /// keep showing the previous cover. Returns false on failure.
    @discardableResult
    func setTripCover(tripID: UUID, familyID: UUID, imageData: Data) async -> Bool {
        // Lowercase: storage RLS matches the family-id segment against a lowercase uuid.
        let path = "\(familyID.uuidString.lowercased())/covers/trip-\(tripID.uuidString.lowercased())-\(UUID().uuidString.lowercased()).jpg"
        struct P: Encodable { let cover_photo_url: String }
        do {
            try await StorageService.upload(path: path, data: imageData, contentType: "image/jpeg")
            try await supabase.from("fam_trips").update(P(cover_photo_url: path)).eq("id", value: tripID).execute()
            flight.noteWrite()
            if let i = trips.firstIndex(where: { $0.id == tripID }) { trips[i].coverPhotoURL = path }
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    /// Persists the framing focal point for a trip's cover photo.
    @discardableResult
    func saveCoverFocus(tripID: UUID, x: Double, y: Double) async -> Bool {
        struct P: Encodable { let cover_focus_x: Double; let cover_focus_y: Double }
        struct Row: Decodable { let id: UUID }
        #if DEBUG
        if DemoMode.isActive {
            if let i = trips.firstIndex(where: { $0.id == tripID }) { trips[i].coverFocusX = x; trips[i].coverFocusY = y }
            return true
        }
        #endif
        do {
            // Ask for the row back: an RLS-refused UPDATE is a silent 204.
            let rows: [Row] = try await supabase.from("fam_trips").update(P(cover_focus_x: x, cover_focus_y: y))
                .eq("id", value: tripID).select("id").execute().value
            guard !rows.isEmpty else { errorMessage = "Only a family admin can change this plan."; return false }
            flight.noteWrite()
            if let i = trips.firstIndex(where: { $0.id == tripID }) { trips[i].coverFocusX = x; trips[i].coverFocusY = y }
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    /// Sets or clears a plan's start time ("HH:mm:ss") on its own, so the plain
    /// trip upsert — which doesn't carry it — never clears it. Nil writes an
    /// explicit JSON null.
    @discardableResult
    func saveStartTime(tripID: UUID, time: String?) async -> Bool {
        let value = time?.nilIfBlank
        struct P: Encodable {
            let start_time: String?
            func encode(to encoder: Encoder) throws {
                var c = encoder.singleValueContainer()
                try c.encode(["start_time": start_time])
            }
        }
        #if DEBUG
        if DemoMode.isActive {
            if let i = trips.firstIndex(where: { $0.id == tripID }) { trips[i].startTime = value }
            return true
        }
        #endif
        do {
            // A filtered-out UPDATE (not a family admin) is a silent 204; ask for
            // the row back so a refusal isn't shown as saved.
            struct Row: Decodable { let id: UUID }
            let rows: [Row] = try await supabase.from("fam_trips").update(P(start_time: value))
                .eq("id", value: tripID).select("id").execute().value
            guard !rows.isEmpty else {
                errorMessage = "Only a family admin can change this plan."
                return false
            }
            flight.noteWrite()
            if let i = trips.firstIndex(where: { $0.id == tripID }) { trips[i].startTime = value }
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    /// Writes the cached forecast onto the trip row.
    func saveWeatherCache(tripID: UUID, cache: WeatherCache) async {
        struct P: Encodable { let weather_cache: WeatherCache }
        do {
            try await supabase.from("fam_trips").update(P(weather_cache: cache)).eq("id", value: tripID).execute()
            flight.noteWrite()
            if let i = trips.firstIndex(where: { $0.id == tripID }) { trips[i].weatherCache = cache }
        } catch { /* non-fatal — caching is best-effort */ }
    }

    /// Clears a trip's cover photo (the storage object is left; the row just
    /// stops pointing at it).
    func clearTripCover(tripID: UUID) async {
        // Explicit JSON null: a synthesized Encodable drops a nil optional, so
        // this used to send an empty update and "Remove cover photo" did nothing.
        struct P: Encodable {
            let cover_photo_url: String?
            func encode(to encoder: Encoder) throws {
                var c = encoder.singleValueContainer()
                try c.encode(["cover_photo_url": cover_photo_url])
            }
        }
        do {
            try await supabase.from("fam_trips").update(P(cover_photo_url: nil)).eq("id", value: tripID).execute()
            flight.noteWrite()
            if let i = trips.firstIndex(where: { $0.id == tripID }) { trips[i].coverPhotoURL = nil }
        } catch { failed("remove the cover photo", error) }
    }

    func setDestinationCover(id: UUID, familyID: UUID, imageData: Data) async {
        let path = "\(familyID.uuidString.lowercased())/covers/dest-\(id.uuidString.lowercased())-\(UUID().uuidString.lowercased()).jpg"
        struct P: Encodable { let cover_photo_url: String }
        do {
            try await StorageService.upload(path: path, data: imageData, contentType: "image/jpeg")
            try await supabase.from("fam_destinations").update(P(cover_photo_url: path)).eq("id", value: id).execute()
            flight.noteWrite()
            if let i = destinations.firstIndex(where: { $0.id == id }) { destinations[i].coverPhotoURL = path }
        } catch { failed("set the cover photo", error) }
    }

    @discardableResult
    func delete(_ trip: Trip) async -> Bool {
        struct IDRow: Decodable { let id: UUID }
        do {
            let rows: [IDRow] = try await supabase.from("fam_trips").delete()
                .eq("id", value: trip.id).select("id").execute().value
            guard !rows.isEmpty else { refused("Couldn't delete the plan. Only a family admin can delete it."); return false }
            flight.noteWrite()
            trips.removeAll { $0.id == trip.id }
            return true
        } catch {
            failed("delete the plan", error)
            return false
        }
    }

    /// Inserts a destination and returns it (for inline "add new" in pickers).
    /// Reuses an existing same-named destination if present.
    @discardableResult
    func createDestination(familyID: UUID, name: String) async -> Destination? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let existing = destinations.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing
        }
        do {
            let row: Destination = try await supabase
                .from("fam_destinations")
                .insert(Destination(familyID: familyID, name: trimmed))
                .select().single().execute().value
            flight.noteWrite()
            destinations.append(row)
            destinations.sort { $0.name < $1.name }
            return row
        } catch {
            failed("add the destination", error)
            return nil
        }
    }

    @discardableResult
    func saveDestination(_ destination: Destination) async -> Bool {
        do {
            try await supabase.from("fam_destinations").upsert(destination).execute()
            flight.noteWrite()
            await load(joining: false)
            return true
        } catch {
            failed("save the destination", error)
            return false
        }
    }

    /// Links a destination to a place (its real location), so any trip using
    /// this destination knows where it is (weather, maps).
    func setDestinationPlace(id: UUID, placeID: UUID?) async {
        struct P: Encodable { let place_id: UUID? }
        do {
            try await supabase.from("fam_destinations").update(P(place_id: placeID)).eq("id", value: id).execute()
            flight.noteWrite()
            if let i = destinations.firstIndex(where: { $0.id == id }) { destinations[i].placeID = placeID }
        } catch { failed("set the location", error) }
    }

    func renameDestination(_ destination: Destination, name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        struct P: Encodable { let name: String }
        do {
            try await supabase.from("fam_destinations").update(P(name: trimmed)).eq("id", value: destination.id).execute()
            flight.noteWrite()
            if let i = destinations.firstIndex(where: { $0.id == destination.id }) { destinations[i].name = trimmed }
        } catch { failed("rename the destination", error) }
    }

    func trips(forDestination id: UUID) -> [Trip] {
        trips.filter { $0.destinationID == id }
            .sorted { ($0.departDate ?? .distantPast) > ($1.departDate ?? .distantPast) }
    }

    func tripCount(forDestination id: UUID) -> Int {
        trips.reduce(0) { $0 + ($1.destinationID == id ? 1 : 0) }
    }

    @discardableResult
    func deleteDestination(_ destination: Destination) async -> Bool {
        do {
            let rows: [WrittenRow] = try await supabase.from("fam_destinations").delete()
                .eq("id", value: destination.id).select("id").execute().value
            try WrittenRows.require(rows)
            flight.noteWrite()
            destinations.removeAll { $0.id == destination.id }
            return true
        } catch {
            failed("delete the destination", error)
            return false
        }
    }
}
