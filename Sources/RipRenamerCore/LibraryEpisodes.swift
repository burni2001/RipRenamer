import Foundation

/// What the library already holds of a series: found by the chosen series (TheTVDB ID, name, year), not by the
/// text of the disc name ("Sgu" for Stargate Universe).
public enum LibraryEpisodes {
    /// The library folder of this series: a `[tvdbid-N]` folder first, then a folder with the series' name (or
    /// the search text or an alias) and its year, then the only folder with that name.
    public static func entry(in index: LibraryIndex, series: SeriesCandidate, query: String) -> LibraryIndex.Entry? {
        if let byID = index.entries.first(where: { $0.tvdbID == series.id }) { return byID }
        let names = [series.name, query] + series.aliases
        let named = index.entries.filter { entry in
            (entry.tvdbID == nil) && names.contains { MovieMatcher.similarity(entry.name, $0) == 1 }
        }
        return named.first(where: { $0.year != nil && $0.year == series.year }) ?? (named.count == 1 ? named[0] : nil)
    }

    /// Season and episode numbers in a file name: "S01E03", "S01E03E04", "S01E03-E04", "S01E03-04" and "1x03".
    public static func parse(fileName: String) -> (season: Int, episodes: [Int])? {
        if let match = DiscLabelParser.firstMatch(#"(?i)\bS(\d{1,2})\s?E(\d{1,3})(?:\s?-?\s?E?(\d{1,3}))?\b"#, in: fileName),
           let season = Int(match.groups[0]), let first = Int(match.groups[1]) {
            if let second = Int(match.groups[2]), second > first, second - first <= 3 {
                return (season, Array(first...second))
            }
            return (season, [first])
        }
        if let single = LibrarySampler.parseEpisode(fileName: fileName) { return (single.season, [single.episode]) }
        return nil
    }

    /// The episodes of `season` that are in the series folder, by number, with the name of the file.
    /// `excluding` are the files being scanned.
    public static func known(in folder: URL, season: Int, excluding: Set<URL> = []) -> [Int: String] {
        var found: [Int: String] = [:]
        for url in Scanner.findVideos(in: folder) where !excluding.contains(url) {
            guard let parsed = parse(fileName: url.lastPathComponent), parsed.season == season else { continue }
            for number in parsed.episodes where found[number] == nil { found[number] = url.lastPathComponent }
        }
        return found
    }

    /// How many episodes lie before the first one that is missing: E01-E04 in the library gives 4.
    /// The next disc starts there.
    public static func leadingRun(_ known: [Int: String], first: Int = 1) -> Int {
        var number = first
        while known[number] != nil { number += 1 }
        return number - first
    }

    /// The file of the library that already holds the episode, if the episode is of this season.
    public static func existingFile(for episode: EpisodeInfo?, season: Int, known: [Int: String]) -> String? {
        guard let episode, episode.season == season else { return nil }
        return known[episode.number]
    }

    /// "S01: E01-E04", for the report.
    public static func summary(_ known: [Int: String], season: Int) -> String {
        guard !known.isEmpty else { return "none of season \(season) found in the library" }
        var ranges: [String] = []
        var start: Int?
        var previous = 0
        for number in known.keys.sorted() + [Int.max] {
            if let from = start, number != previous + 1 {
                ranges.append(from == previous ? String(format: "E%02d", from) : String(format: "E%02d-E%02d", from, previous))
                start = nil
            }
            if number != Int.max {
                if start == nil { start = number }
                previous = number
            }
        }
        return String(format: "S%02d: ", season) + ranges.joined(separator: ", ")
    }
}
