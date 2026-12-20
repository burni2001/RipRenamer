import Foundation

/// What the user typed into the series search: a TheTVDB ID, a link to a series, or a name.
public enum SeriesReference: Equatable, Sendable {
    case id(Int)
    /// The last part of `thetvdb.com/series/<slug>`.
    case slug(String)
    case name(String)

    /// "81189" and links with `?id=81189`, `/dereferrer/series/81189` or `/series/breaking-bad` become IDs
    /// or slugs. Anything else is a name. Empty text gives nil.
    public static func parse(_ input: String) -> SeriesReference? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber), let id = Int(text) { return .id(id) }
        guard text.lowercased().contains("thetvdb.com") else { return .name(text) }
        if let match = DiscLabelParser.firstMatch(#"(?i)/dereferrer/series/(\d+)"#, in: text), let id = Int(match.groups[0]) {
            return .id(id)
        }
        if let match = DiscLabelParser.firstMatch(#"(?i)[?&]id=(\d+)"#, in: text), let id = Int(match.groups[0]) {
            return .id(id)
        }
        if let match = DiscLabelParser.firstMatch(#"(?i)/series/([^/?#\s]+)"#, in: text) {
            let part = match.groups[0]
            if let id = Int(part) { return .id(id) }
            return .slug(part.lowercased())
        }
        return .name(text)
    }
}

public enum SeriesLookup {
    /// The candidates for what the user typed: one series for an ID or a link, the ranked search results for a name.
    public static func candidates(for text: String, database: SeriesDatabase) async throws -> [SeriesCandidate] {
        switch SeriesReference.parse(text) {
        case nil:
            return []
        case let .id(id)?:
            return single(try await database.series(id: id))
        case let .slug(slug)?:
            return single(try await database.series(slug: slug))
        case let .name(name)?:
            let (plain, year) = SeriesMatcher.splitYear(name)
            return try await SeriesMatcher.match(query: plain, year: year, database: database)
        }
    }

    private static func single(_ candidate: SeriesCandidate?) -> [SeriesCandidate] {
        guard var found = candidate else { return [] }
        found.score = 1
        return [found]
    }
}

extension SeriesDatabase {
    /// One series by TheTVDB ID. Databases that cannot look it up answer nil.
    public func series(id: Int) async throws -> SeriesCandidate? { nil }
    /// One series by the slug of its TheTVDB page.
    public func series(slug: String) async throws -> SeriesCandidate? { nil }
}
