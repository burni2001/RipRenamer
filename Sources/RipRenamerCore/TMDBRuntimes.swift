import Foundation

/// Episode lengths from TMDB. They are usually closer to the real files than TheTVDB's rounded runtimes.
public protocol EpisodeRuntimeSource: Sendable {
    /// Runtimes in minutes for the series with this TheTVDB ID, keyed by "season-number" and by air date.
    func runtimes(tvdbID: Int, seasons: [Int]) async throws -> TMDBRuntimes
}

public struct TMDBRuntimes: Sendable, Equatable {
    public var byEpisode: [String: Int]
    public var byAirDate: [String: Int]

    public init(byEpisode: [String: Int] = [:], byAirDate: [String: Int] = [:]) {
        self.byEpisode = byEpisode
        self.byAirDate = byAirDate
    }

    /// Replaces TheTVDB runtimes where TMDB knows the episode. Regular episodes are matched by
    /// season and number; specials by air date, because TMDB numbers its specials differently.
    public func apply(to episodes: [EpisodeInfo]) -> [EpisodeInfo] {
        episodes.map { episode in
            var episode = episode
            let runtime: Int?
            if episode.season == 0 {
                runtime = episode.aired.flatMap { byAirDate[String($0.prefix(10))] }
            } else {
                runtime = byEpisode["\(episode.season)-\(episode.number)"]
            }
            if let runtime, runtime > 0 { episode.runtime = runtime }
            return episode
        }
    }
}

extension TMDBClient: EpisodeRuntimeSource {
    public func runtimes(tvdbID: Int, seasons: [Int]) async throws -> TMDBRuntimes {
        let found: FindResult = try await get("find/\(tvdbID)", query: [URLQueryItem(name: "external_source", value: "tvdb_id")])
        guard let tvID = found.tv_results.first?.id else { return TMDBRuntimes() }
        var result = TMDBRuntimes()
        for season in Set(seasons).sorted() {
            guard let details: SeasonDetails = try? await get("tv/\(tvID)/season/\(season)", query: []) else { continue }
            result.merge(details)
        }
        return result
    }

    struct FindResult: Decodable {
        struct TV: Decodable { var id: Int }
        var tv_results: [TV]
    }

    struct SeasonDetails: Decodable {
        struct Episode: Decodable {
            var season_number: Int?
            var episode_number: Int?
            var runtime: Int?
            var air_date: String?
        }
        var episodes: [Episode]?
    }
}

extension TMDBRuntimes {
    mutating func merge(_ details: TMDBClient.SeasonDetails) {
        for episode in details.episodes ?? [] {
            guard let runtime = episode.runtime, runtime > 0 else { continue }
            if let season = episode.season_number, let number = episode.episode_number {
                byEpisode["\(season)-\(number)"] = runtime
            }
            if let date = episode.air_date, date.count >= 10 { byAirDate[String(date.prefix(10))] = runtime }
        }
    }
}
