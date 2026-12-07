import Foundation

/// An episode file from the user's own library, with the episode number its (correct) name says.
/// Used to test the recognition on real, already named files: the app is given only what a disc would tell
/// it (series name, season) and has to find the episode from the content, then the name is the answer key.
public struct SampledFile: Sendable, Equatable {
    public var url: URL
    public var series: String
    public var year: Int?
    public var season: Int
    public var episode: Int

    public init(url: URL, series: String, year: Int?, season: Int, episode: Int) {
        self.url = url
        self.series = series
        self.year = year
        self.season = season
        self.episode = episode
    }
}

public enum LibrarySampler {
    /// "…S01E10…" or "…1x10…" → (1, 10).
    public static func parseEpisode(fileName: String) -> (season: Int, episode: Int)? {
        if let match = DiscLabelParser.firstMatch(#"(?i)\bS(\d{1,2})\s?E(\d{1,3})\b"#, in: fileName) {
            return (Int(match.groups[0])!, Int(match.groups[1])!)
        }
        if let match = DiscLabelParser.firstMatch(#"(?i)\b(\d{1,2})x(\d{2,3})\b"#, in: fileName) {
            return (Int(match.groups[0])!, Int(match.groups[1])!)
        }
        return nil
    }

    static func isSeasonFolder(_ name: String) -> Bool {
        DiscLabelParser.firstMatch(#"(?i)^(?:season|staffel|series)\s*\d+$|^specials?$"#, in: name) != nil
    }

    /// The series a file belongs to: its folder, or the folder above a "Season 1" folder.
    public static func series(of file: URL) -> (name: String, year: Int?) {
        var folder = file.deletingLastPathComponent()
        if isSeasonFolder(folder.lastPathComponent) { folder = folder.deletingLastPathComponent() }
        let entry = LibraryIndex.parse(folder)
        return (entry.name, entry.year)
    }

    /// Picks `seasons` random seasons (with at least two episodes) from the series folders and up to
    /// `maxFilesPerSeason` random episodes of each. The same seed gives the same sample.
    public static func sample(roots: [URL], seasons: Int, maxFilesPerSeason: Int, seed: UInt64, series only: String? = nil,
                              fileManager: FileManager = .default) -> [SampledFile] {
        var groups: [String: [SampledFile]] = [:]
        for root in roots {
            for file in Scanner.findVideos(in: root, fileManager: fileManager) {
                guard let number = parseEpisode(fileName: file.lastPathComponent) else { continue }
                let series = series(of: file)
                if let only, !only.isEmpty, CreditMatcher.normalize(series.name) != CreditMatcher.normalize(only) { continue }
                let key = "\(file.deletingLastPathComponent().path)#\(number.season)"
                groups[key, default: []].append(SampledFile(url: file, series: series.name, year: series.year,
                                                            season: number.season, episode: number.episode))
            }
        }
        var random = SplitMix64(seed: seed)
        var keys = groups.filter { $0.value.count >= 2 }.keys.sorted()
        keys.shuffle(using: &random)
        var result: [SampledFile] = []
        for key in keys.prefix(seasons) {
            var files = groups[key]!.sorted { $0.episode < $1.episode }
            files.shuffle(using: &random)
            result += files.prefix(maxFilesPerSeason).sorted { $0.episode < $1.episode }
        }
        return result
    }
}

/// Small deterministic generator, so a sample can be repeated from its seed.
public struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
