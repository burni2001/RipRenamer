import Foundation

/// Finds the series in a disc label that says more than the series name, such as
/// "Show - Some Title", "Show: Series 3 - Disc 2" or "Show The Complete Fifth Season".
/// Candidate names are tried from the longest to the shortest; the longest one TheTVDB knows well wins.
public enum SeriesNameSearch {
    public struct Resolution: Sendable, Equatable {
        /// The part of the label that names the series.
        public var series: String
        /// The words of the label left over, to be read for season, disc and episode title.
        public var remainder: String
        public var candidates: [SeriesCandidate]
    }

    /// A candidate counts as a match when its name (or alias) is this similar to the search text.
    public static let goodScore = 0.8
    public static let maxQueries = 8

    /// Search texts from a label, longest first: the whole label, the text before each separator
    /// (" - ", ":", "–", "—"), each such part alone, and word prefixes with fewer words.
    public static func queries(for title: String) -> [String] {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [String] = []
        func add(_ text: String) {
            let t = text.trimmingCharacters(in: CharacterSet(charactersIn: " -–—:;,.")).trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, !result.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) else { return }
            result.append(t)
        }
        add(cleaned)
        // "Stargate SG1" is "Stargate SG-1" on TheTVDB: also try letters+digits words with a hyphen.
        add(cleaned.replacingOccurrences(of: #"\b([A-Za-z]{2,4})(\d{1,2})\b"#, with: "$1-$2", options: .regularExpression))
        let parts = cleaned.components(separatedBy: CharacterSet(charactersIn: ":–—"))
            .flatMap { $0.components(separatedBy: " - ") }
        // Cumulative prefixes, longest first.
        for count in stride(from: parts.count - 1, through: 1, by: -1) { add(parts[..<count].joined(separator: " - ")) }
        // Word prefixes of the first part.
        let words = (parts.first ?? "").split(separator: " ").map(String.init)
        if words.count >= 2 { for count in stride(from: words.count - 1, through: 1, by: -1) { add(words[..<count].joined(separator: " ")) } }
        // The other parts on their own, as a last resort.
        for part in parts.dropFirst() { add(part) }
        return Array(result.prefix(maxQueries))
    }

    /// Searches the candidates in order and returns the first one with a good match. Results are cached in `cache`.
    public static func resolve(title: String, year: Int?, database: SeriesDatabase,
                               cache: inout [String: [SeriesCandidate]]) async throws -> Resolution? {
        for query in queries(for: title) {
            let key = query.lowercased() + "|" + (year.map(String.init) ?? "")
            let found: [SeriesCandidate]
            if let cached = cache[key] { found = cached } else {
                found = try await SeriesMatcher.match(query: query, year: year, database: database)
                cache[key] = found
            }
            guard let best = found.first, nameSimilarity(best, query) >= goodScore else { continue }
            return Resolution(series: query, remainder: remainder(of: title, without: query), candidates: found)
        }
        return nil
    }

    static func nameSimilarity(_ candidate: SeriesCandidate, _ query: String) -> Double {
        ([candidate.name] + candidate.aliases).map { MovieMatcher.similarity(query, $0) }.max() ?? 0
    }

    /// The words of `title` that are not part of `series` (compared by normalized words, in order).
    public static func remainder(of title: String, without series: String) -> String {
        let words = title.split(whereSeparator: { $0 == " " }).map(String.init)
        let wanted = series.split(separator: " ").map { CreditMatcher.normalize(String($0)) }.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return title }
        let normalized = words.map(CreditMatcher.normalize)
        for start in 0..<words.count {
            var index = start, matched = 0
            while index < words.count, matched < wanted.count {
                if normalized[index].isEmpty { index += 1; continue }
                guard normalized[index] == wanted[matched] else { break }
                matched += 1
                index += 1
            }
            if matched == wanted.count {
                return (Array(words[..<start]) + Array(words[index...])).joined(separator: " ")
            }
        }
        return title
    }
}

/// Reads what is left of a disc label after the series name: numbers next to a word are the season
/// ("Staffel 9", "10. Staffel", "Saison 4", "Fifth Season"), numbers next to a disc word are the disc,
/// and the other words are hints for an episode title.
public enum LabelRemainder {
    public struct Result: Sendable, Equatable {
        public var season: Int?
        public var disc: Int?
        /// Words not used for season or disc, in order.
        public var words: [String]
    }

    static let discWords: Set<String> = ["disc", "disk", "dvd", "bd", "cd", "teil", "d"]
    static let ordinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
        "ninth": 9, "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15]

    /// "ST2" -> ["ST", "2"]. Only two or more letters followed by one or two digits; everything else stays whole.
    static func splitGlued(_ token: String) -> [String] {
        guard let match = DiscLabelParser.firstMatch(#"^(\p{L}{2,})(\d{1,2})$"#, in: token) else { return [token] }
        return match.groups
    }

    public static func analyze(_ text: String) -> Result {
        // A word and its number written together ("ST2", "DVD3") are read like "ST 2" and "DVD 3".
        let tokens = text.split(whereSeparator: { $0.isWhitespace || "-–—:;,()[]".contains($0) })
            .flatMap { splitGlued(String($0)) }
        func number(_ token: String) -> Int? {
            let lower = token.lowercased()
            if let value = ordinals[lower] { return value }
            let digits = lower.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .replacingOccurrences(of: #"(st|nd|rd|th)$"#, with: "", options: .regularExpression)
            guard let value = Int(digits), (0...99).contains(value) else { return nil }
            return value
        }
        func isWord(_ token: String) -> Bool {
            token.rangeOfCharacter(from: .letters) != nil && number(token) == nil
        }
        var used = Set<Int>()
        var season: Int?, disc: Int?
        // Disc first: a number right after (or before) a disc word.
        for (index, token) in tokens.enumerated() where disc == nil && discWords.contains(token.lowercased()) {
            if index + 1 < tokens.count, let value = number(tokens[index + 1]) {
                disc = value; used.insert(index); used.insert(index + 1)
            } else if index > 0, !used.contains(index - 1), let value = number(tokens[index - 1]) {
                disc = value; used.insert(index); used.insert(index - 1)
            }
        }
        // Season: a number or ordinal next to another word, in any language. A word before the number wins
        // ("Staffel 9"), then a word after it ("10. Staffel").
        for (index, token) in tokens.enumerated() where season == nil && !used.contains(index) {
            guard let value = number(token) else { continue }
            if index > 0, !used.contains(index - 1), isWord(tokens[index - 1]), !discWords.contains(tokens[index - 1].lowercased()),
               true {
                season = value; used.insert(index); used.insert(index - 1)
            } else if index + 1 < tokens.count, !used.contains(index + 1), isWord(tokens[index + 1]),
                      !discWords.contains(tokens[index + 1].lowercased()) {
                season = value; used.insert(index); used.insert(index + 1)
            }
        }
        let words = tokens.enumerated().filter { !used.contains($0.offset) }.map(\.element)
        return Result(season: season, disc: disc, words: words)
    }
}
