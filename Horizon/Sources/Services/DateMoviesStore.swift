import Foundation
import Observation
import Supabase

/// Read-only view of Popcorn's `fam_movies` for movie dates: the movies linked to
/// dates, plus the whole movie library once the picker is opened.
@Observable
@MainActor
final class DateMoviesStore {
    private(set) var library: [DateMovie] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private var linked: [UUID: DateMovie] = [:]
    /// Identifies the library load that owns `isLoading`; an account change bumps it
    /// so an old flight neither publishes nor clears the new account's flag.
    @ObservationIgnored private var libraryLoadID = 0

    private static let columns = "id,title,poster_url,release_date,year,status,watcher_ids,tmdb_status"

    /// Sign-out or a different account (horizon#2).
    func resetForAccountChange() {
        libraryLoadID += 1
        isLoading = false
        library = []
        linked = [:]
        error = nil
    }

    func movie(_ id: UUID?) -> DateMovie? {
        guard let id else { return nil }
        return linked[id] ?? library.first { $0.id == id }
    }

    func loadLibrary() async {
        #if DEBUG
        if DemoMode.isActive { library = Self.demoMovies; return }
        #endif
        guard !isLoading else { return }
        libraryLoadID += 1
        let loadID = libraryLoadID
        isLoading = true
        defer { if loadID == libraryLoadID { isLoading = false } }
        let epoch = LoadEpoch.current
        do {
            let rows: [DateMovie] = try await supabase
                .from("fam_movies")
                .select(Self.columns)
                .eq("media_type", value: "movie")
                .order("title")
                .limit(1000)
                .execute()
                .value
            guard LoadFlight.isCurrent(epoch), loadID == libraryLoadID else { return }
            library = rows
            // A fresh library row wins over an earlier linked fetch.
            for movie in library where linked[movie.id] != nil { linked[movie.id] = movie }
            error = nil
        } catch {
            guard LoadFlight.isCurrent(epoch), loadID == libraryLoadID else { return }
            self.error = error.localizedDescription
        }
    }

    /// Fetches the linked movies not already held (`force` re-reads them all).
    /// A failure is quiet: the card shows without its movie and the next load retries.
    func resolve(ids: [UUID], force: Bool = false) async {
        #if DEBUG
        if DemoMode.isActive {
            for movie in Self.demoMovies where ids.contains(movie.id) { linked[movie.id] = movie }
            return
        }
        #endif
        let epoch = LoadEpoch.current
        let wanted = Array(Set(ids)).filter { force || movie($0) == nil }
        // Chunked so the `.in` filter can't outgrow the request URL.
        for start in stride(from: 0, to: wanted.count, by: 100) {
            let chunk = Array(wanted[start..<min(start + 100, wanted.count)])
            do {
                let found: [DateMovie] = try await supabase
                    .from("fam_movies")
                    .select(Self.columns)
                    .in("id", values: chunk)
                    .limit(chunk.count)
                    .execute()
                    .value
                guard LoadFlight.isCurrent(epoch) else { return }
                for movie in found { linked[movie.id] = movie }
            } catch {
                return
            }
        }
    }

    #if DEBUG
    private static let demoMovies: [DateMovie] = {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return [
            DateMovie(title: "Dune: Part Three",
                      releaseDate: cal.date(byAdding: .day, value: 10, to: today), year: 2026),
            DateMovie(title: "Paddington 2", year: 2017, status: "want", watcherIDs: [UUID()]),
            DateMovie(title: "Arrival", year: 2016, status: "watched"),
        ]
    }()
    #endif
}
