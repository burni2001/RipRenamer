import Foundation

/// A TMDB movie with a score saying how well it fits a file.
public struct MovieCandidate: Sendable, Equatable, Identifiable {
    public var id: Int
    public var title: String
    public var originalTitle: String?
    public var year: Int?
    /// Minutes, when known.
    public var runtime: Int?
    public var score: Double

    public init(id: Int, title: String, originalTitle: String? = nil, year: Int? = nil,
                runtime: Int? = nil, score: Double = 0) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.runtime = runtime
        self.score = score
    }
}

public enum MovieMatcher {
    /// How many search results get a details request (for the runtime).
    public static let detailLimit = 5

    /// TMDB language for titles: German title when the rip has German audio.
    public static func language(for quality: Quality?) -> String {
        (quality?.language ?? "").hasPrefix("German") ? "de-DE" : "en-US"
    }

    /// Search text from the disc label without edition words.
    public static func query(for label: DiscLabel, fileName: String) -> String {
        let stripped = Edition.strip(label.title)
        if !stripped.isEmpty { return stripped }
        return Edition.strip(DiscLabelParser.parse(fileName).title)
    }

    /// Searches TMDB and returns candidates, best first.
    public static func match(query: String, year: Int?, durationSeconds: TimeInterval?,
                             language: String, database: MovieDatabase) async throws -> [MovieCandidate] {
        var results = try await database.searchMovies(query: query, year: year, language: language)
        if results.isEmpty, year != nil {
            // Disc years are sometimes the release year of the disc, not the film.
            results = try await database.searchMovies(query: query, year: nil, language: language)
        }

        var candidates: [MovieCandidate] = []
        for (index, result) in results.prefix(15).enumerated() {
            var candidate = MovieCandidate(id: result.id, title: result.title,
                                           originalTitle: result.originalTitle, year: result.year)
            if index < detailLimit, let details = try? await database.movieDetails(id: result.id, language: language) {
                candidate.title = details.title
                candidate.originalTitle = details.originalTitle ?? candidate.originalTitle
                candidate.year = details.year ?? candidate.year
                candidate.runtime = details.runtime
            }
            candidate.score = score(candidate, query: query, year: year, durationSeconds: durationSeconds)
            candidates.append(candidate)
        }
        return candidates.sorted { $0.score > $1.score }
    }

    /// 0...1: half title, a fifth year, the rest runtime.
    public static func score(_ candidate: MovieCandidate, query: String, year: Int?,
                             durationSeconds: TimeInterval?) -> Double {
        let titleScore = max(similarity(query, candidate.title),
                             similarity(query, candidate.originalTitle ?? ""))

        let yearScore: Double
        switch (year, candidate.year) {
        case let (wanted?, found?):
            let diff = abs(wanted - found)
            yearScore = diff == 0 ? 1 : (diff == 1 ? 0.7 : 0)
        default:
            yearScore = 0.5
        }

        let runtimeScore: Double
        if let seconds = durationSeconds, let runtime = candidate.runtime, runtime > 0 {
            let diff = abs(seconds / 60 - Double(runtime))
            switch diff {
            case ...3: runtimeScore = 1
            case ...10: runtimeScore = 0.6
            case ...20: runtimeScore = 0.3
            default: runtimeScore = 0
            }
        } else {
            runtimeScore = 0.5
        }
        return titleScore * 0.5 + yearScore * 0.2 + runtimeScore * 0.3
    }

    /// Confidence of the best candidate: its score, lowered when the runner-up is nearly as good.
    public static func confidence(_ candidates: [MovieCandidate]) -> Double {
        guard let best = candidates.first else { return 0 }
        if candidates.count > 1, best.score - candidates[1].score < 0.05 {
            return min(best.score, 0.6)
        }
        return best.score
    }

    /// Word overlap after normalizing case, accents and punctuation. 1 = same words.
    public static func similarity(_ a: String, _ b: String) -> Double {
        let left = words(a)
        let right = words(b)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        if left == right { return 1 }
        let common = Set(left).intersection(right).count
        return 2 * Double(common) / Double(left.count + right.count)
    }

    /// "sg1" and "sg-1" compare equal: letter/digit boundaries separate words.
    static func splitLettersAndDigits(_ word: Substring) -> [String] {
        var parts: [String] = []
        var current = ""
        var lastWasDigit: Bool?
        for character in word {
            let isDigit = character.isNumber
            if let last = lastWasDigit, last != isDigit, !current.isEmpty {
                parts.append(current)
                current = ""
            }
            current.append(character)
            lastWasDigit = isDigit
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    static func words(_ text: String) -> [String] {
        SceneNameBuilder.sceneTitle(text).lowercased()
            .split(whereSeparator: { $0 == "." || $0 == "-" })
            .flatMap(splitLettersAndDigits)
            .filter { !["the", "a", "an", "der", "die", "das"].contains($0) }
    }
}
