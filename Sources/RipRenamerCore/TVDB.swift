import Foundation

public enum TheTVDB {
    /// Attribution required for the free TheTVDB API tier.
    public static let attribution = "Metadata provided by TheTVDB. Please consider adding missing information or subscribing."
    public static let website = URL(string: "https://thetvdb.com")!
    /// The attribution text links here, as in TheTVDB's sample.
    public static let subscribe = URL(string: "https://thetvdb.com/subscribe")!
    public static let attributionLead = "Metadata provided by TheTVDB."
    public static let attributionCall = "Please consider adding missing information or subscribing."
}

/// Which episode numbering to use. TheTVDB calls these season types.
public enum EpisodeOrder: String, Sendable, CaseIterable, Identifiable {
    case aired = "default"
    case dvd = "dvd"
    /// Works out per series which of the two the library uses (see `OrderDetector`).
    case auto = "auto"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .aired: return "Aired (usual default)"
        case .dvd: return "DVD"
        case .auto: return "Automatic (learn from library)"
        }
    }
    /// The season type in TheTVDB's URLs.
    public var tvdbPath: String { self == .dvd ? "dvd" : "default" }
}

public struct SeriesCandidate: Sendable, Equatable, Identifiable {
    public var id: Int
    public var name: String
    public var year: Int?
    /// Names in other languages, used for matching.
    public var aliases: [String]
    public var score: Double
    public var imageURL: URL?
    public var network: String?
    public var overview: String?
    public var country: String?

    public init(id: Int, name: String, year: Int? = nil, aliases: [String] = [], score: Double = 0,
                imageURL: URL? = nil, network: String? = nil, overview: String? = nil, country: String? = nil) {
        self.id = id
        self.name = name
        self.year = year
        self.aliases = aliases
        self.score = score
        self.imageURL = imageURL
        self.network = network
        self.overview = overview
        self.country = country
    }
}

public struct EpisodeInfo: Sendable, Equatable, Identifiable {
    public var id: Int
    public var season: Int
    public var number: Int
    public var name: String?
    /// Minutes.
    public var runtime: Int?
    public var aired: String?
    /// A still from the episode, when TheTVDB has one.
    public var imageURL: URL?
    /// For specials: where TheTVDB places them ("Airs before season 7, episode 1" / "airs after season 10").
    public var airsBeforeSeason: Int?
    public var airsBeforeEpisode: Int?
    public var airsAfterSeason: Int?
    /// The runtime of the other source when TheTVDB and TMDB disagree: either may be the wrong one.
    public var altRuntime: Int?
    /// The title in TheTVDB's original language when `name` is a translation.
    public var originalName: String?

    /// Titles to compare with another source: the shown one and the original.
    public var allNames: [String] { [name, originalName].compactMap { $0 }.filter { !$0.isEmpty } }

    /// Whether TheTVDB places this special in the season ("airs before season N+1, episode 1" counts too).
    public func isPlaced(inSeason number: Int) -> Bool {
        airsBeforeSeason == number || airsAfterSeason == number
            || (airsBeforeSeason == number + 1 && (airsBeforeEpisode ?? 1) <= 1)
    }

    /// The listed runtime (of either source) that is closest to the given length in minutes.
    public func runtime(near minutes: Double) -> Int? {
        [runtime, altRuntime].compactMap { $0 }.filter { $0 > 0 }.min { abs(Double($0) - minutes) < abs(Double($1) - minutes) }
    }

    public init(id: Int, season: Int, number: Int, name: String? = nil, runtime: Int? = nil, aired: String? = nil,
                imageURL: URL? = nil, airsBeforeSeason: Int? = nil, airsBeforeEpisode: Int? = nil,
                airsAfterSeason: Int? = nil, altRuntime: Int? = nil) {
        self.altRuntime = altRuntime
        self.airsBeforeSeason = airsBeforeSeason
        self.airsBeforeEpisode = airsBeforeEpisode
        self.airsAfterSeason = airsAfterSeason
        self.id = id
        self.season = season
        self.number = number
        self.name = name
        self.runtime = runtime
        self.aired = aired
        self.imageURL = imageURL
    }

    public var code: String { String(format: "S%02dE%02d", season, number) }
}

/// Series lookups. A protocol so tests can use canned answers.
public protocol SeriesDatabase: Sendable {
    func searchSeries(query: String, year: Int?) async throws -> [SeriesCandidate]
    /// All episodes of a series in the given order. `language` is a 3-letter code such as "deu" or "eng".
    func episodes(seriesID: Int, order: EpisodeOrder, language: String) async throws -> [EpisodeInfo]
    /// One series by TheTVDB ID or by the slug of its page (see the extension below for the default).
    func series(id: Int) async throws -> SeriesCandidate?
    func series(slug: String) async throws -> SeriesCandidate?
}

public enum TVDBError: Error, LocalizedError, Equatable {
    case missingKey
    case invalidKey
    case http(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingKey: return "No TheTVDB API key. Add it in Settings → Services."
        case .invalidKey: return "TheTVDB rejected the API key. Check it in Settings → Services."
        case let .http(status): return "TheTVDB answered with HTTP \(status)."
        case .invalidResponse: return "TheTVDB sent an unreadable answer."
        }
    }
}

/// TheTVDB API v4 client. Logs in once and reuses the token (valid for a month).
public actor TVDBClient: SeriesDatabase {
    public static let baseURL = URL(string: "https://api4.thetvdb.com/v4/")!

    let apiKey: String
    let session: URLSession
    var token: String?

    public init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    public func searchSeries(query: String, year: Int?) async throws -> [SeriesCandidate] {
        var items = [URLQueryItem(name: "query", value: query), URLQueryItem(name: "type", value: "series")]
        if let year { items.append(URLQueryItem(name: "year", value: String(year))) }
        let response: Envelope<[SearchHit]> = try await get("search", query: items)
        return (response.data ?? []).compactMap(\.candidate)
    }

    public func series(id: Int) async throws -> SeriesCandidate? {
        do {
            let response: Envelope<SeriesRecord> = try await get("series/\(id)", query: [])
            return response.data?.candidate
        } catch TVDBError.http(404) { return nil }
    }

    public func series(slug: String) async throws -> SeriesCandidate? {
        do {
            let response: Envelope<SeriesRecord> = try await get("series/slug/\(slug)", query: [])
            return response.data?.candidate
        } catch TVDBError.http(404) { return nil }
    }

    public func episodes(seriesID: Int, order: EpisodeOrder, language: String) async throws -> [EpisodeInfo] {
        let base = try await pagedEpisodes("series/\(seriesID)/episodes/\(order.tvdbPath)", translated: false)
        // Translated names; missing translations keep the default name.
        guard let translated = try? await pagedEpisodes(
            "series/\(seriesID)/episodes/\(order.tvdbPath)/\(language)", translated: true) else { return base }
        let names = Dictionary(translated.compactMap { episode in episode.name.map { (episode.id, $0) } },
                               uniquingKeysWith: { first, _ in first })
        return base.map { episode in
            var episode = episode
            if let name = names[episode.id]?.nilIfBlank {
                if name != episode.name { episode.originalName = episode.name }
                episode.name = name
            }
            return episode
        }
    }

    /// TheTVDB returns artwork as full URLs or as paths below artworks.thetvdb.com.
    static func artworkURL(_ value: String?) -> URL? {
        guard let value = value?.nilIfBlank else { return nil }
        if value.hasPrefix("http") { return URL(string: value) }
        return URL(string: "https://artworks.thetvdb.com" + (value.hasPrefix("/") ? "" : "/") + value)
    }

    // MARK: - Requests

    func pagedEpisodes(_ path: String, translated: Bool) async throws -> [EpisodeInfo] {
        var all: [EpisodeInfo] = []
        var page = 0
        while page < 20 {
            let items = [URLQueryItem(name: "page", value: String(page))]
            let records: [EpisodeRecord]
            let next: String?
            if translated {
                let response: Envelope<TranslatedEpisodes> = try await get(path, query: items)
                records = response.data?.episodes ?? []
                next = response.links?.next
            } else {
                let response: Envelope<SeriesEpisodes> = try await get(path, query: items)
                records = response.data?.episodes ?? []
                next = response.links?.next
            }
            all += records.compactMap(\.episode)
            guard let next, !next.isEmpty, !records.isEmpty else { break }
            page += 1
        }
        return all
    }

    func login() async throws -> String {
        if let token { return token }
        guard !apiKey.isEmpty else { throw TVDBError.missingKey }
        var request = URLRequest(url: TVDBClient.baseURL.appendingPathComponent("login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["apikey": apiKey])
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw TVDBError.invalidKey }
        guard status == 200 else { throw TVDBError.http(status) }
        guard let token = try? JSONDecoder().decode(Envelope<LoginData>.self, from: data).data?.token else {
            throw TVDBError.invalidResponse
        }
        self.token = token
        return token
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem], retry: Bool = true) async throws -> T {
        let token = try await login()
        var components = URLComponents(url: TVDBClient.baseURL.appendingPathComponent(path),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = query
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401, retry {
            self.token = nil
            return try await get(path, query: query, retry: false)
        }
        guard status == 200 else { throw status == 401 ? TVDBError.invalidKey : TVDBError.http(status) }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw TVDBError.invalidResponse
        }
    }

    // MARK: - JSON

    struct Envelope<T: Decodable>: Decodable {
        var data: T?
        var links: Links?
    }

    struct Links: Decodable {
        var next: String?
    }

    struct LoginData: Decodable {
        var token: String
    }

    struct SeriesEpisodes: Decodable {
        var episodes: [EpisodeRecord]?
    }

    /// Same shape as `SeriesEpisodes`: the language route returns the series with translated
    /// episode names directly under `data.episodes`.
    struct TranslatedEpisodes: Decodable {
        var episodes: [EpisodeRecord]?
    }

    struct EpisodeRecord: Decodable {
        var id: Int?
        var seasonNumber: Int?
        var number: Int?
        var name: String?
        var runtime: Int?
        var aired: String?
        var image: String?
        var airsBeforeSeason: Int?
        var airsBeforeEpisode: Int?
        var airsAfterSeason: Int?

        var episode: EpisodeInfo? {
            guard let id, let seasonNumber, let number else { return nil }
            return EpisodeInfo(id: id, season: seasonNumber, number: number, name: name?.nilIfBlank,
                               runtime: runtime, aired: aired, imageURL: TVDBClient.artworkURL(image),
                               airsBeforeSeason: airsBeforeSeason, airsBeforeEpisode: airsBeforeEpisode,
                               airsAfterSeason: airsAfterSeason)
        }
    }

    /// The base record of one series (`series/{id}`).
    struct SeriesRecord: Decodable {
        var id: Int?
        var name: String?
        var image: String?
        var firstAired: String?
        var overview: String?
        var originalCountry: String?
        var aliases: [Alias]?

        struct Alias: Decodable { var name: String? }

        enum CodingKeys: String, CodingKey { case id, name, image, firstAired, overview, originalCountry, aliases }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try? container.decode(Int.self, forKey: .id)
            name = try? container.decode(String.self, forKey: .name)
            image = try? container.decode(String.self, forKey: .image)
            firstAired = try? container.decode(String.self, forKey: .firstAired)
            overview = try? container.decode(String.self, forKey: .overview)
            originalCountry = try? container.decode(String.self, forKey: .originalCountry)
            aliases = try? container.decode([Alias].self, forKey: .aliases)
        }

        var candidate: SeriesCandidate? {
            guard let id, let name = name?.nilIfBlank else { return nil }
            let (plain, nameYear) = SeriesMatcher.splitYear(name)
            return SeriesCandidate(id: id, name: plain, year: nameYear ?? firstAired.flatMap { Int($0.prefix(4)) },
                                   aliases: (aliases ?? []).compactMap { $0.name?.nilIfBlank },
                                   imageURL: TVDBClient.artworkURL(image), overview: overview?.nilIfBlank,
                                   country: originalCountry?.nilIfBlank)
        }
    }

    struct SearchHit: Decodable {
        var tvdbID: String?
        var name: String?
        var year: String?
        var translations: [String: String]?
        var aliases: [String]?
        var imageURL: String?
        var network: String?
        var overview: String?
        var overviews: [String: String]?
        var country: String?

        enum CodingKeys: String, CodingKey {
            case tvdbID = "tvdb_id"
            case imageURL = "image_url"
            case name, year, translations, aliases, network, overview, overviews, country
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            tvdbID = try? container.decode(String.self, forKey: .tvdbID)
            name = try? container.decode(String.self, forKey: .name)
            year = try? container.decode(String.self, forKey: .year)
            translations = try? container.decode([String: String].self, forKey: .translations)
            aliases = try? container.decode([String].self, forKey: .aliases)
            imageURL = try? container.decode(String.self, forKey: .imageURL)
            network = try? container.decode(String.self, forKey: .network)
            overview = try? container.decode(String.self, forKey: .overview)
            overviews = try? container.decode([String: String].self, forKey: .overviews)
            country = try? container.decode(String.self, forKey: .country)
        }

        var candidate: SeriesCandidate? {
            guard let tvdbID, let id = Int(tvdbID), let name else { return nil }
            let others = Array((translations ?? [:]).values) + (aliases ?? [])
            // TheTVDB tells same-named series apart with "(2005)" in the name; keep that year, not in the name.
            // A name without Latin letters (e.g. Japanese) would be stripped to nothing in file names:
            // use the English translation or the first Latin alias instead.
            let hasLatin: (String) -> Bool = { $0.range(of: "[A-Za-z]{2}", options: .regularExpression) != nil }
            var displayName = name
            if !hasLatin(name) {
                displayName = [translations?["eng"]].compactMap { $0 }.first(where: hasLatin)
                    ?? (aliases ?? []).first(where: hasLatin) ?? name
            }
            let (plain, nameYear) = SeriesMatcher.splitYear(displayName)
            return SeriesCandidate(id: id, name: plain, year: nameYear ?? year.flatMap { Int($0.prefix(4)) }, aliases: others,
                                   imageURL: TVDBClient.artworkURL(imageURL), network: network?.nilIfBlank,
                                   overview: (overviews?["deu"] ?? overviews?["eng"] ?? overview)?.nilIfBlank,
                                   country: country?.nilIfBlank)
        }
    }
}

/// A language the user can choose for a series' episode titles.
public struct TitleLanguage: Sendable, Hashable {
    /// TheTVDB language code, e.g. "eng".
    public var code: String
    public var name: String
}

public enum SeriesMatcher {
    /// "Doctor Who (2005)" → ("Doctor Who", 2005). Names without a trailing year are returned as they are.
    public static func splitYear(_ name: String) -> (String, Int?) {
        guard let match = DiscLabelParser.firstMatch(#"\s*\((19\d{2}|20\d{2})\)\s*$"#, in: name) else { return (name, nil) }
        let plain = String(name[..<match.range.lowerBound]).trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? (name, nil) : (plain, Int(match.groups[0]))
    }

    /// TheTVDB language for episode titles: German when the rip has German audio.
    public static func language(for quality: Quality?) -> String {
        (quality?.language ?? "").hasPrefix("German") ? "deu" : "eng"
    }

    /// Languages the user can pick for a series' episode titles (TheTVDB code → menu name).
    public static let titleLanguages = [TitleLanguage(code: "eng", name: "English"), TitleLanguage(code: "deu", name: "German")]

    /// The title language for a file: the one chosen for its series, else the one of its audio.
    public static func language(for quality: Quality?, chosen: String?) -> String {
        chosen ?? language(for: quality)
    }

    /// The same episodes with their titles from another language list (matched by TheTVDB ID).
    /// Episodes the other list has no title for keep theirs.
    public static func retitled(_ episodes: [EpisodeInfo], with other: [EpisodeInfo]) -> [EpisodeInfo] {
        let names = Dictionary(other.compactMap { e in e.name.map { (e.id, $0) } }, uniquingKeysWith: { first, _ in first })
        return episodes.map { episode in
            var episode = episode
            if let name = names[episode.id] { episode.name = name }
            return episode
        }
    }

    public static func match(query: String, year: Int?, database: SeriesDatabase) async throws -> [SeriesCandidate] {
        var results = try await database.searchSeries(query: query, year: year)
        if results.isEmpty, year != nil {
            results = try await database.searchSeries(query: query, year: nil)
        }
        return results.prefix(15).map { candidate in
            var candidate = candidate
            candidate.score = score(candidate, query: query, year: year)
            return candidate
        }
        .enumerated()
        // Stable sort: equal scores keep TheTVDB's own ranking.
        .sorted { ($0.element.score, -$0.offset) > ($1.element.score, -$1.offset) }
        .map(\.element)
    }

    static func score(_ candidate: SeriesCandidate, query: String, year: Int?) -> Double {
        let names = [candidate.name] + candidate.aliases
        let titleScore = names.map { MovieMatcher.similarity(query, $0) }.max() ?? 0
        let yearScore: Double
        switch (year, candidate.year) {
        case let (wanted?, found?): yearScore = abs(wanted - found) <= 1 ? 1 : 0
        default: yearScore = 0.5
        }
        return titleScore * 0.8 + yearScore * 0.2
    }

    /// Confidence of the best candidate, lowered when the runner-up scores the same
    /// (e.g. "Doctor Who" 1963, 2005 and 2023).
    public static func confidence(_ candidates: [SeriesCandidate]) -> Double {
        guard let best = candidates.first else { return 0 }
        if candidates.count > 1, best.score - candidates[1].score < 0.05 { return min(best.score, 0.5) }
        return best.score
    }
}
