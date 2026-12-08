import Foundation

/// The slice of a Popcorn `fam_movies` row a date needs. Horizon only reads it.
struct DateMovie: Decodable, Identifiable, Hashable {
    let id: UUID
    let title: String
    var posterURL: String?
    var releaseDate: Date?
    var year: Int?
    var status: String?
    var watcherIDs: [UUID] = []
    var tmdbStatus: String?

    enum CodingKeys: String, CodingKey {
        case id, title, year, status
        case posterURL = "poster_url"
        case releaseDate = "release_date"
        case watcherIDs = "watcher_ids"
        case tmdbStatus = "tmdb_status"
    }

    init(id: UUID = UUID(), title: String, posterURL: String? = nil, releaseDate: Date? = nil,
         year: Int? = nil, status: String? = nil, watcherIDs: [UUID] = []) {
        self.id = id
        self.title = title
        self.posterURL = posterURL
        self.releaseDate = releaseDate
        self.year = year
        self.status = status
        self.watcherIDs = watcherIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id          = try c.decode(UUID.self, forKey: .id)
        title       = try c.decode(String.self, forKey: .title)
        posterURL   = try c.decodeIfPresent(String.self, forKey: .posterURL)
        releaseDate = try decodeDateOnlyIfPresent(c, forKey: .releaseDate)
        year        = try c.decodeIfPresent(Int.self, forKey: .year)
        status      = try c.decodeIfPresent(String.self, forKey: .status)
        watcherIDs  = try c.decodeIfPresent([UUID].self, forKey: .watcherIDs) ?? []
        tmdbStatus  = try c.decodeIfPresent(String.self, forKey: .tmdbStatus)
    }

    /// The movie's title, unless the date is already named after it.
    func title(besides dateTitle: String) -> String? {
        title.localizedCaseInsensitiveCompare(dateTitle) == .orderedSame ? nil : title
    }

    /// The picker's three groups; each movie appears in exactly one.
    static func pickerSections(_ movies: [DateMovie], today: Date = Date())
        -> (inTheaters: [DateMovie], wanted: [DateMovie], rest: [DateMovie]) {
        let cal = Calendar.current
        let start = cal.startOfDay(for: today)
        let from = cal.date(byAdding: .day, value: -90, to: start) ?? start
        let to = cal.date(byAdding: .day, value: 60, to: start) ?? start
        var inTheaters: [DateMovie] = [], wanted: [DateMovie] = [], rest: [DateMovie] = []
        for movie in movies {
            if let released = movie.releaseDate, released.isOnOrAfter(from), released.isOnOrBefore(to) {
                inTheaters.append(movie)
            } else if movie.status == "want", !movie.watcherIDs.isEmpty {
                wanted.append(movie)
            } else {
                rest.append(movie)
            }
        }
        inTheaters.sort { ($0.releaseDate ?? .distantPast) < ($1.releaseDate ?? .distantPast) }
        return (inTheaters, wanted, rest)
    }
}
