import Foundation

/// What TMDB knows about one episode: its length (usually closer to the real file than TheTVDB's),
/// the people in its credits, and its stills.
public struct TMDBEpisode: Sendable, Equatable {
    public var season: Int
    public var number: Int
    public var runtime: Int?
    public var airDate: String?
    public var writers: [String]
    public var directors: [String]
    public var guests: [String]
    public var stills: [URL]

    public init(season: Int, number: Int, runtime: Int? = nil, airDate: String? = nil, writers: [String] = [],
                directors: [String] = [], guests: [String] = [], stills: [URL] = []) {
        self.season = season
        self.number = number
        self.runtime = runtime
        self.airDate = airDate
        self.writers = writers
        self.directors = directors
        self.guests = guests
        self.stills = stills
    }
}

/// TMDB's episodes of one series, looked up by its TheTVDB ID.
public struct TMDBSeries: Sendable, Equatable {
    public var tvID: Int?
    public var episodes: [TMDBEpisode]

    public init(tvID: Int? = nil, episodes: [TMDBEpisode] = []) {
        self.tvID = tvID
        self.episodes = episodes
    }

    /// The TMDB episode for a TheTVDB episode. Regular episodes by season and number (aired order);
    /// specials by air date, because TMDB numbers its specials differently.
    public func episode(for episode: EpisodeInfo) -> TMDBEpisode? {
        if episode.season == 0 {
            guard let aired = episode.aired?.prefix(10), aired.count == 10 else { return nil }
            return episodes.first { $0.season == 0 && $0.airDate?.prefix(10) == aired }
        }
        let byNumber = episodes.first { $0.season == episode.season && $0.number == episode.number }
        // TheTVDB and TMDB sometimes number a season differently. When the air date of the numbered episode
        // is off but exactly one episode of the season aired on TheTVDB's date, that one is meant.
        guard let aired = episode.aired.flatMap({ Self.day($0) }) else { return byNumber }
        if let byNumber, let date = byNumber.airDate.flatMap({ Self.day($0) }), abs(date - aired) <= 1 { return byNumber }
        let sameDay = episodes.filter { candidate in
            candidate.season == episode.season && (candidate.airDate.flatMap { Self.day($0) }.map { abs($0 - aired) <= 1 } ?? false)
        }
        return sameDay.count == 1 ? sameDay[0] : byNumber
    }

    /// "2018-10-04" → days since 1970, or nil.
    static func day(_ text: String) -> Int? {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        return Int(date.timeIntervalSince1970 / 86400)
    }

    /// Replaces TheTVDB runtimes where TMDB knows the episode.
    public func applyRuntimes(to list: [EpisodeInfo]) -> [EpisodeInfo] {
        list.map { info in
            var info = info
            if let runtime = episode(for: info)?.runtime, runtime > 0 { info.runtime = runtime }
            return info
        }
    }

    /// Credits per TheTVDB episode ID, for reading them in the video.
    public func credits(for list: [EpisodeInfo]) -> [Int: CreditMatcher.Credits] {
        var result: [Int: CreditMatcher.Credits] = [:]
        for info in list {
            guard let tmdb = episode(for: info) else { continue }
            result[info.id] = CreditMatcher.Credits(writers: tmdb.writers, directors: tmdb.directors, guests: tmdb.guests)
        }
        return result
    }
}

public protocol EpisodeDetailsSource: Sendable {
    func series(tvdbID: Int, seasons: [Int]) async throws -> TMDBSeries
    func stills(tvID: Int, season: Int, number: Int) async throws -> [URL]
}

extension TMDBClient: EpisodeDetailsSource {
    public static let imageBase = URL(string: "https://image.tmdb.org/t/p/w780")!

    public func series(tvdbID: Int, seasons: [Int]) async throws -> TMDBSeries {
        let found: FindResult = try await get("find/\(tvdbID)", query: [URLQueryItem(name: "external_source", value: "tvdb_id")])
        guard let tvID = found.tv_results.first?.id else { return TMDBSeries() }
        var result = TMDBSeries(tvID: tvID)
        for season in Set(seasons).sorted() {
            guard let details: SeasonDetails = try? await get("tv/\(tvID)/season/\(season)", query: []) else { continue }
            result.episodes += details.tmdbEpisodes
        }
        return result
    }

    public func stills(tvID: Int, season: Int, number: Int) async throws -> [URL] {
        let images: EpisodeImages = try await get("tv/\(tvID)/season/\(season)/episode/\(number)/images", query: [])
        return images.urls
    }

    struct FindResult: Decodable {
        struct TV: Decodable { var id: Int }
        var tv_results: [TV]
    }

    struct SeasonDetails: Decodable {
        struct Person: Decodable {
            var name: String?
            var job: String?
        }
        struct Episode: Decodable {
            var season_number: Int?
            var episode_number: Int?
            var runtime: Int?
            var air_date: String?
            var crew: [Person]?
            var guest_stars: [Person]?
        }
        var episodes: [Episode]?

        var tmdbEpisodes: [TMDBEpisode] {
            (episodes ?? []).compactMap { episode in
                guard let season = episode.season_number, let number = episode.episode_number else { return nil }
                let crew = episode.crew ?? []
                func names(_ jobs: Set<String>) -> [String] {
                    crew.filter { jobs.contains($0.job ?? "") }.compactMap(\.name)
                }
                return TMDBEpisode(season: season, number: number, runtime: episode.runtime,
                                   airDate: episode.air_date?.nilIfBlank,
                                   writers: names(["Writer", "Teleplay", "Screenplay", "Story"]),
                                   directors: names(["Director"]),
                                   guests: (episode.guest_stars ?? []).compactMap(\.name))
            }
        }
    }

    struct EpisodeImages: Decodable {
        struct Still: Decodable { var file_path: String? }
        var stills: [Still]?

        /// At most four stills per episode.
        var urls: [URL] {
            (stills ?? []).compactMap(\.file_path).prefix(4).map { TMDBClient.imageBase.appendingPathComponent($0) }
        }
    }
}
