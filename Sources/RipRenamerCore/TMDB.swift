import Foundation

public struct MovieSearchResult: Decodable, Sendable, Equatable {
    public var id: Int
    public var title: String
    public var originalTitle: String?
    public var releaseDate: String?

    public init(id: Int, title: String, originalTitle: String? = nil, releaseDate: String? = nil) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.releaseDate = releaseDate
    }

    enum CodingKeys: String, CodingKey {
        case id, title
        case originalTitle = "original_title"
        case releaseDate = "release_date"
    }

    public var year: Int? { TMDB.year(from: releaseDate) }
}

public struct MovieDetails: Decodable, Sendable, Equatable {
    public var id: Int
    public var title: String
    public var originalTitle: String?
    public var releaseDate: String?
    /// Minutes.
    public var runtime: Int?
    public var imdbID: String?

    public init(id: Int, title: String, originalTitle: String? = nil, releaseDate: String? = nil,
                runtime: Int? = nil, imdbID: String? = nil) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.releaseDate = releaseDate
        self.runtime = runtime
        self.imdbID = imdbID
    }

    enum CodingKeys: String, CodingKey {
        case id, title, runtime
        case originalTitle = "original_title"
        case releaseDate = "release_date"
        case imdbID = "imdb_id"
    }

    public var year: Int? { TMDB.year(from: releaseDate) }
}

/// Movie lookups. A protocol so tests can use canned answers.
public protocol MovieDatabase: Sendable {
    func searchMovies(query: String, year: Int?, language: String) async throws -> [MovieSearchResult]
    func movieDetails(id: Int, language: String) async throws -> MovieDetails
}

public enum TMDBError: Error, LocalizedError, Equatable {
    case missingKey
    case invalidKey
    case http(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingKey: return "No TMDB API key. Add it in Settings → Services."
        case .invalidKey: return "TMDB rejected the API key. Check it in Settings → Services."
        case let .http(status): return "TMDB answered with HTTP \(status)."
        case .invalidResponse: return "TMDB sent an unreadable answer."
        }
    }
}

/// The Movie Database (TMDB) API v3 client.
/// Accepts either the short v3 "API key" or the long v4 "API Read Access Token".
public struct TMDBClient: MovieDatabase {
    public static let baseURL = URL(string: "https://api.themoviedb.org/3/")!

    let key: String
    let session: URLSession

    public init(key: String, session: URLSession = .shared) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    /// Read access tokens are JWTs ("eyJ…"); plain API keys are 32 hex characters.
    var usesBearerToken: Bool { key.hasPrefix("eyJ") }

    public func searchMovies(query: String, year: Int?, language: String) async throws -> [MovieSearchResult] {
        var items = [URLQueryItem(name: "query", value: query),
                     URLQueryItem(name: "language", value: language),
                     URLQueryItem(name: "include_adult", value: "false")]
        if let year { items.append(URLQueryItem(name: "year", value: String(year))) }
        let page: SearchPage = try await get("search/movie", query: items)
        return page.results
    }

    public func movieDetails(id: Int, language: String) async throws -> MovieDetails {
        try await get("movie/\(id)", query: [URLQueryItem(name: "language", value: language)])
    }

    struct SearchPage: Decodable {
        var results: [MovieSearchResult]
    }

    func request(_ path: String, query: [URLQueryItem]) -> URLRequest {
        var components = URLComponents(url: TMDBClient.baseURL.appendingPathComponent(path),
                                       resolvingAgainstBaseURL: false)!
        var items = query
        if !usesBearerToken { items.append(URLQueryItem(name: "api_key", value: key)) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if usesBearerToken { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.timeoutInterval = 20
        return request
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem]) async throws -> T {
        guard !key.isEmpty else { throw TMDBError.missingKey }
        let (data, response) = try await session.data(for: request(path, query: query))
        guard let http = response as? HTTPURLResponse else { throw TMDBError.invalidResponse }
        switch http.statusCode {
        case 200: break
        case 401: throw TMDBError.invalidKey
        default: throw TMDBError.http(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw TMDBError.invalidResponse
        }
    }
}

public enum TMDB {
    /// Attribution TMDB asks every app using its API to show.
    public static let attribution = "This product uses the TMDB API but is not endorsed or certified by TMDB."
    public static let website = URL(string: "https://www.themoviedb.org")!

    static func year(from date: String?) -> Int? {
        guard let date, date.count >= 4 else { return nil }
        return Int(date.prefix(4))
    }
}

public enum TheTVDB {
    /// Attribution required for the free TheTVDB API tier.
    public static let attribution = "Metadata provided by TheTVDB. Please consider adding missing information or subscribing."
    public static let website = URL(string: "https://thetvdb.com")!
}
