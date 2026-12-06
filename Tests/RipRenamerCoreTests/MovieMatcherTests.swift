import Foundation
import Testing
@testable import RipRenamerCore

/// Canned TMDB answers.
struct FakeMovieDatabase: MovieDatabase {
    var searchResults: [String: [MovieSearchResult]]
    var details: [Int: MovieDetails]

    func searchMovies(query: String, year: Int?, language: String) async throws -> [MovieSearchResult] {
        searchResults["\(query)|\(year.map(String.init) ?? "-")"] ?? []
    }

    func movieDetails(id: Int, language: String) async throws -> MovieDetails {
        guard let found = details[id] else { throw TMDBError.http(404) }
        return found
    }
}

@Suite struct MovieMatcherTests {
    let matrixResults = [
        MovieSearchResult(id: 604, title: "The Matrix Reloaded", releaseDate: "2003-05-15"),
        MovieSearchResult(id: 603, title: "The Matrix", releaseDate: "1999-03-31"),
        MovieSearchResult(id: 14543, title: "The Matrix Revisited", releaseDate: "2001-11-19")
    ]
    let matrixDetails: [Int: MovieDetails] = [
        603: MovieDetails(id: 603, title: "Matrix", originalTitle: "The Matrix", releaseDate: "1999-03-31", runtime: 136),
        604: MovieDetails(id: 604, title: "Matrix Reloaded", originalTitle: "The Matrix Reloaded", releaseDate: "2003-05-15", runtime: 138),
        14543: MovieDetails(id: 14543, title: "The Matrix Revisited", releaseDate: "2001-11-19", runtime: 123)
    ]

    @Test func picksTitleYearAndRuntimeMatch() async throws {
        let database = FakeMovieDatabase(searchResults: ["The Matrix|1999": matrixResults], details: matrixDetails)
        let candidates = try await MovieMatcher.match(query: "The Matrix", year: 1999, durationSeconds: 136 * 60,
                                                      language: "de-DE", database: database)
        #expect(candidates.first?.id == 603)
        #expect(candidates.first?.title == "Matrix")
        #expect(candidates.first?.runtime == 136)
        #expect(MovieMatcher.confidence(candidates) >= Classifier.askThreshold)
    }

    @Test func retriesWithoutYear() async throws {
        let database = FakeMovieDatabase(searchResults: ["The Matrix|-": matrixResults], details: matrixDetails)
        let candidates = try await MovieMatcher.match(query: "The Matrix", year: 2008, durationSeconds: 136 * 60,
                                                      language: "en-US", database: database)
        #expect(candidates.first?.id == 603)
    }

    @Test func runtimeDecidesBetweenSameTitles() async throws {
        let results = [MovieSearchResult(id: 1, title: "Scream", releaseDate: "1996-12-20"),
                       MovieSearchResult(id: 2, title: "Scream", releaseDate: "2022-01-12")]
        let details = [1: MovieDetails(id: 1, title: "Scream", releaseDate: "1996-12-20", runtime: 111),
                       2: MovieDetails(id: 2, title: "Scream", releaseDate: "2022-01-12", runtime: 114)]
        let database = FakeMovieDatabase(searchResults: ["Scream|-": results], details: details)
        let candidates = try await MovieMatcher.match(query: "Scream", year: nil, durationSeconds: 111 * 60,
                                                      language: "en-US", database: database)
        // Both fit within 3 minutes: the app must ask.
        #expect(MovieMatcher.confidence(candidates) < Classifier.askThreshold)
    }

    @Test func noResults() async throws {
        let database = FakeMovieDatabase(searchResults: [:], details: [:])
        let candidates = try await MovieMatcher.match(query: "Nothing", year: 1999, durationSeconds: nil,
                                                      language: "en-US", database: database)
        #expect(candidates.isEmpty)
        #expect(MovieMatcher.confidence(candidates) == 0)
    }

    @Test func similarityIgnoresCaseAndArticles() {
        #expect(MovieMatcher.similarity("A NIGHTMARE ON ELM STREET", "A Nightmare on Elm Street") == 1)
        #expect(MovieMatcher.similarity("Matrix", "The Matrix") == 1)
        #expect(MovieMatcher.similarity("Rambo", "Alien") == 0)
    }

    @Test func languageFollowsAudio() {
        let german = Quality(resolution: "1080p", source: "BluRay", video: "AVC", audio: nil, language: "German.DL")
        let english = Quality(resolution: "1080p", source: "BluRay", video: "AVC", audio: nil, language: nil)
        #expect(MovieMatcher.language(for: german) == "de-DE")
        #expect(MovieMatcher.language(for: english) == "en-US")
    }

    @Test func searchQueryDropsEditionWords() {
        let label = DiscLabel(title: "Rambo Extended")
        #expect(MovieMatcher.query(for: label, fileName: "x_t00.mkv") == "Rambo")
    }

    @Test func clientUsesBearerForReadAccessToken() {
        let token = TMDBClient(key: "eyJhbGciOiJIUzI1NiJ9.abc")
        let request = token.request("movie/603", query: [])
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer eyJhbGciOiJIUzI1NiJ9.abc")
        #expect(request.url?.query?.contains("api_key") != true)

        let key = TMDBClient(key: "0123456789abcdef0123456789abcdef")
        let keyRequest = key.request("movie/603", query: [])
        #expect(keyRequest.url?.query?.contains("api_key=0123456789abcdef0123456789abcdef") == true)
        #expect(keyRequest.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func decodesSearchResponse() throws {
        let json = #"{"page":1,"results":[{"id":603,"title":"Matrix","original_title":"The Matrix","release_date":"1999-03-31","popularity":80.1}],"total_results":1}"#
        let page = try JSONDecoder().decode(TMDBClient.SearchPage.self, from: Data(json.utf8))
        #expect(page.results == [MovieSearchResult(id: 603, title: "Matrix", originalTitle: "The Matrix", releaseDate: "1999-03-31")])
        #expect(page.results.first?.year == 1999)
    }
}
