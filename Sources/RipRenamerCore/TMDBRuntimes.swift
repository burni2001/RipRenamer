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
    public var name: String?
    /// The TMDB series the episode lives in, when it is not the one it was looked up for (nil: that one).
    public var tvID: Int?

    public init(season: Int, number: Int, runtime: Int? = nil, airDate: String? = nil, writers: [String] = [],
                directors: [String] = [], guests: [String] = [], stills: [URL] = [], name: String? = nil, tvID: Int? = nil) {
        self.name = name
        self.tvID = tvID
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
    /// Specials TheTVDB lists under this series but TMDB keeps under a related series (the 2023 specials of Doctor Who
    /// are in the new series on TMDB, but in the 2005 one on TheTVDB), found by title and air date.
    public var foreign: [TMDBEpisode] = []

    public init(tvID: Int? = nil, episodes: [TMDBEpisode] = []) {
        self.tvID = tvID
        self.episodes = episodes
    }

    /// Adds the specials of `other` (a related series' specials) that match a TheTVDB special of `list` which this
    /// series has no TMDB episode for: same air date (±1 day) and the same title in one of its names.
    public mutating func adoptForeignSpecials(from other: TMDBSeries, for list: [EpisodeInfo]) {
        guard let otherID = other.tvID else { return }
        for info in list where info.season == 0 && episode(for: info) == nil {
            guard let aired = info.aired.flatMap({ Self.day($0) }) else { continue }
            let titles = Set(info.allNames.map(CreditMatcher.normalize))
            let hits = other.episodes.filter { candidate in
                guard let date = candidate.airDate.flatMap({ Self.day($0) }), abs(date - aired) <= 1 else { return false }
                return candidate.name.map { titles.contains(CreditMatcher.normalize($0)) } ?? false
            }
            guard hits.count == 1, !foreign.contains(where: { $0.tvID == otherID && $0.season == hits[0].season && $0.number == hits[0].number })
            else { continue }
            var adopted = hits[0]
            adopted.tvID = otherID
            foreign.append(adopted)
        }
    }

    /// The TMDB episode for a TheTVDB episode. Regular episodes by season and number (aired order);
    /// specials by air date, because TMDB numbers its specials differently.
    public func episode(for episode: EpisodeInfo) -> TMDBEpisode? {
        if episode.season == 0 {
            guard let aired = episode.aired?.prefix(10), aired.count == 10 else { return nil }
            if let own = ownSpecial(for: episode, aired: String(aired)) { return own }
            let titles = Set(episode.allNames.map(CreditMatcher.normalize))
            return foreign.first { f in
                f.airDate.map({ String($0.prefix(10)) }) == String(aired) && (f.name.map { titles.contains(CreditMatcher.normalize($0)) } ?? false)
            }
        }
        return regularEpisode(for: episode)
    }

    private func ownSpecial(for episode: EpisodeInfo, aired: String) -> TMDBEpisode? {
        let sameDay = episodes.filter { $0.season == 0 && $0.airDate.map { String($0.prefix(10)) } == aired }
        if sameDay.count <= 1 { return sameDay.first }
        // Several specials on one day (the episode and its "Extra" show): only a matching title links them.
        let titles = Set(episode.allNames.map(CreditMatcher.normalize))
        let named = sameDay.filter { tmdb in tmdb.name.map { titles.contains(CreditMatcher.normalize($0)) } ?? false }
        return named.count == 1 ? named[0] : nil
    }

    private func regularEpisode(for episode: EpisodeInfo) -> TMDBEpisode? {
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

    /// TheTVDB's episodes numbered the way TMDB (and so a media server with TMDB as episode source) numbers them.
    /// Each episode is found by its title, else by its air date, else by its number; the ID stays TheTVDB's.
    /// Episodes TMDB doesn't know keep TheTVDB's numbers.
    public func relabel(_ list: [EpisodeInfo]) -> [EpisodeInfo] {
        guard !episodes.isEmpty else { return list }
        var used = Set<String>()
        func key(_ e: TMDBEpisode) -> String { "\(e.season)x\(e.number)" }
        // Same-day TheTVDB episodes, in order, to pair them with same-day TMDB episodes in order.
        var tvdbByDay: [Int: [EpisodeInfo]] = [:]
        for info in list { if let day = info.aired.flatMap({ Self.day($0) }) { tvdbByDay[day, default: []].append(info) } }
        func byTitle(_ info: EpisodeInfo) -> TMDBEpisode? {
            let special = info.season == 0
            let titles = Set(info.allNames.map(CreditMatcher.normalize).filter { $0.count >= 4 })
            guard !titles.isEmpty else { return nil }
            let named = episodes.filter { ($0.season == 0) == special && !used.contains(key($0))
                && titles.contains($0.name.map(CreditMatcher.normalize) ?? "") }
            if named.count == 1 { return named[0] }
            return named.first { $0.season == info.season && $0.number == info.number }
        }
        func match(_ info: EpisodeInfo) -> TMDBEpisode? {
            let special = info.season == 0
            let pool = episodes.filter { ($0.season == 0) == special && !used.contains(key($0)) }
            let byNumber = pool.first { $0.season == info.season && $0.number == info.number }
            guard let day = info.aired.flatMap({ Self.day($0) }) else { return byNumber }
            if let byNumber, let date = byNumber.airDate.flatMap({ Self.day($0) }), abs(date - day) <= 1 { return byNumber }
            let sameDay = pool.filter { $0.airDate.flatMap { Self.day($0) }.map { abs($0 - day) <= 1 } ?? false }
                .sorted { ($0.season, $0.number) < ($1.season, $1.number) }
            if sameDay.count == 1 { return sameDay[0] }
            let siblings = (tvdbByDay[day] ?? []).filter { ($0.season == 0) == special }.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
            if sameDay.count > 1, let index = siblings.firstIndex(where: { $0.id == info.id }), index < sameDay.count {
                return sameDay[index]
            }
            return byNumber
        }
        // Regular episodes first in TheTVDB order, so a title match claims its TMDB episode before a fallback does.
        var result: [Int: EpisodeInfo] = [:]
        let ordered = list.sorted { ($0.season == 0 ? 1 : 0, $0.season, $0.number) < ($1.season == 0 ? 1 : 0, $1.season, $1.number) }
        // First the episodes whose title TMDB has too, then the rest by date and number.
        for info in ordered {
            guard let tmdb = byTitle(info) else { continue }
            used.insert(key(tmdb))
            var copy = info
            copy.season = tmdb.season
            copy.number = tmdb.number
            result[info.id] = copy
        }
        for info in ordered where result[info.id] == nil {
            var copy = info
            if let tmdb = match(info) {
                used.insert(key(tmdb))
                copy.season = tmdb.season
                copy.number = tmdb.number
            }
            result[info.id] = copy
        }
        return list.map { result[$0.id] ?? $0 }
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
            if let runtime = episode(for: info)?.runtime, runtime > 0 {
                if let old = info.runtime, old > 0, old != runtime { info.altRuntime = old }
                info.runtime = runtime
            }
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
        var wanted = Set(seasons)
        if wanted.isEmpty {
            // All seasons, specials included.
            let details: SeriesDetails = try await get("tv/\(tvID)", query: [])
            wanted = Set((details.seasons ?? []).compactMap(\.season_number))
        }
        for season in wanted.sorted() {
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

    struct SeriesDetails: Decodable {
        struct Season: Decodable { var season_number: Int? }
        var seasons: [Season]?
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
            var name: String?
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
                                   guests: (episode.guest_stars ?? []).compactMap(\.name),
                                   name: episode.name?.nilIfBlank)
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
