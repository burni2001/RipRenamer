import Foundation

public enum LibraryNames {
    /// Name for comparing library folders: case, accents, "&"/"and", punctuation, "(year)" and "[tvdbid-N]" are ignored.
    public static func normalize(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\((19|20)\d{2}\)"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "&", with: " and ")
        s = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        s = s.replacingOccurrences(of: "[’'`´]", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }
}

/// Where a file ends up in the library, and what is wrong with that if anything.
public struct Placement: Equatable, Sendable {
    public var operations: [RenameOperation]
    /// Folder of the main file.
    public var folder: URL
    /// Folders that do not exist yet, outermost first.
    public var newFolders: [URL]
    /// Set when the file cannot be placed (ambiguous series, library not mounted).
    public var problem: String?
    /// Existing series and season folders renamed to the library scheme in the same run, before the file
    /// moves in; season folders first. Shared by every episode of the series, so callers add each once.
    public var folderRenames: [RenameOperation] = []
}

/// Works out library destinations: existing series folders, season folder spelling, new series, movies.
public struct LibraryPlacer: Sendable {
    public let seriesRoots: [URL]
    public let movieRoot: URL?
    public let newSeriesRoot: URL?
    private let entries: [LibraryIndex.Entry]

    public init(seriesRoots: [URL], movieRoot: URL?, newSeriesRoot: URL? = nil,
                fileManager: FileManager = .default) {
        self.seriesRoots = seriesRoots
        self.movieRoot = movieRoot
        self.newSeriesRoot = newSeriesRoot
        self.entries = LibraryIndex.load(roots: seriesRoots, fileManager: fileManager).entries
    }

    // MARK: Series

    public enum SeriesFolder: Equatable, Sendable {
        case existing(URL)
        case new(URL)
        case ambiguous([URL])
        case unavailable

        private static func plain(_ url: URL) -> String {
            var p = url.path
            while p.count > 1, p.hasSuffix("/") { p.removeLast() }
            return p
        }

        /// Compares folders by path: a trailing slash makes no difference.
        public static func == (a: SeriesFolder, b: SeriesFolder) -> Bool {
            switch (a, b) {
            case let (.existing(x), .existing(y)), let (.new(x), .new(y)): return plain(x) == plain(y)
            case let (.ambiguous(x), .ambiguous(y)): return x.map(plain) == y.map(plain)
            case (.unavailable, .unavailable): return true
            default: return false
            }
        }
    }

    public func seriesFolder(name: String, year: Int?, tvdbID: Int?,
                             fileManager: FileManager = .default) -> SeriesFolder {
        let key = LibraryNames.normalize(name)
        var hits = entries.filter { LibraryNames.normalize($0.name) == key }
        if hits.count > 1, let tvdbID {
            let byID = hits.filter { $0.tvdbID == tvdbID }
            if !byID.isEmpty { hits = byID }
        }
        if hits.count > 1, let year {
            let byYear = hits.filter { $0.year == year }
            if !byYear.isEmpty { hits = byYear }
        }
        // A folder with a different year is another series (Doctor Who 2005 vs 2023).
        if let year, hits.count == 1, let other = hits[0].year, other != year,
           hits[0].tvdbID == nil || hits[0].tvdbID != tvdbID {
            hits = []
        }
        if hits.count == 1 { return .existing(Self.clean(hits[0].folder)) }
        if hits.count > 1 { return .ambiguous(hits.map { Self.clean($0.folder) }) }
        guard let root = newRoot(fileManager: fileManager) else { return .unavailable }
        let folderName = tvdbID.map { Self.seriesFolderName(name: name, year: year, tvdbID: $0) }
            ?? Self.safeComponent(year.map { "\(name) (\($0))" } ?? name)
        return .new(Self.clean(root.appendingPathComponent(folderName)))
    }

    /// The root for new series: the chosen one, else the mounted root with the most free space.
    public func newRoot(fileManager: FileManager = .default) -> URL? {
        if let newSeriesRoot { return fileManager.fileExists(atPath: newSeriesRoot.path) ? newSeriesRoot : nil }
        let mounted = seriesRoots.filter { fileManager.fileExists(atPath: $0.path) }
        return mounted.max { Self.freeSpace($0) < Self.freeSpace($1) }
    }

    static func freeSpace(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Same path without a trailing slash, so URLs compare equal.
    static func clean(_ url: URL) -> URL { URL(fileURLWithPath: url.path) }

    /// "Name (Year) [tvdbid-N]", the same name Rename Library gives the folder.
    static func seriesFolderName(name: String, year: Int?, tvdbID: Int) -> String {
        LibrarySeriesRenamer.seriesFolderName(SeriesCandidate(id: tvdbID, name: name, year: year))
    }

    static func safeComponent(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    // MARK: Season folders

    private static func parseSeason(_ folderName: String) -> (word: String, season: Int, padded: Bool)? {
        guard let regex = try? NSRegularExpression(pattern: #"^(season|staffel|series)[ ._-]*(\d+)$"#,
                                                   options: .caseInsensitive) else { return nil }
        let range = NSRange(folderName.startIndex..., in: folderName)
        guard let m = regex.firstMatch(in: folderName, range: range),
              let w = Range(m.range(at: 1), in: folderName), let d = Range(m.range(at: 2), in: folderName),
              let number = Int(folderName[d]) else { return nil }
        return (String(folderName[w]), number, folderName[d].count > 1 && folderName[d].hasPrefix("0"))
    }

    /// Folder name for a season inside a series folder, in the spelling the series already uses.
    public func seasonFolderName(in seriesFolder: URL, season: Int, fileManager: FileManager = .default) -> String {
        let names = ((try? fileManager.contentsOfDirectory(
            at: seriesFolder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent).sorted()
        let parsed = names.compactMap { name in Self.parseSeason(name).map { (name: name, info: $0) } }
        if season == 0 {
            if let zero = parsed.first(where: { $0.info.season == 0 }) { return zero.name }
            if let specials = names.first(where: { LibraryNames.normalize($0) == "specials" }) { return specials }
            return "Specials"
        }
        if let hit = parsed.first(where: { $0.info.season == season }) { return hit.name }
        let others = parsed.filter { $0.info.season != 0 }
        let words = Dictionary(grouping: others, by: { $0.info.word.lowercased() }).max { $0.value.count < $1.value.count }
        let word = words?.value.first?.info.word ?? "Season"
        let padded = others.filter(\.info.padded).count * 2 > others.count && !others.isEmpty
        return "\(word) " + (padded ? String(format: "%02d", season) : String(season))
    }

    // MARK: Placement

    public func placeEpisode(file: URL, name: String, series: String, year: Int?, tvdbID: Int?, season: Int,
                             fileManager: FileManager = .default) -> Placement {
        switch seriesFolder(name: series, year: year, tvdbID: tvdbID, fileManager: fileManager) {
        case .unavailable:
            return Placement(operations: [], folder: file.deletingLastPathComponent(), newFolders: [],
                             problem: "No series folder is available. Is the library volume mounted?")
        case let .ambiguous(folders):
            return Placement(operations: [], folder: file.deletingLastPathComponent(), newFolders: [],
                             problem: "Several library folders match \"\(series)\": "
                                 + folders.map(\.lastPathComponent).joined(separator: ", "))
        case let .new(folder):
            let target = Self.clean(folder.appendingPathComponent(EpisodeNameParser.seasonFolderName(season)))
            return Placement(operations: FilePlanner.operations(for: file, name: name, in: target, fileManager: fileManager),
                             folder: target, newFolders: Self.missingFolders(target, fileManager), problem: nil)
        case let .existing(folder):
            return placeInExisting(folder, file: file, name: name, series: series, year: year, tvdbID: tvdbID,
                                   season: season, fileManager: fileManager)
        }
    }

    /// An existing series folder: its series and season folder get the library scheme ("Name (Year) [tvdbid-N]",
    /// "Season N", "Specials") in the same run, so there is never a second folder next to the old one.
    /// A target name that is already taken by another folder is a problem; folders are never merged.
    private func placeInExisting(_ folder: URL, file: URL, name: String, series: String, year: Int?, tvdbID: Int?,
                                 season: Int, fileManager: FileManager) -> Placement {
        func failed(_ text: String) -> Placement {
            Placement(operations: [], folder: file.deletingLastPathComponent(), newFolders: [], problem: text)
        }
        let seasonName = EpisodeNameParser.seasonFolderName(season)
        let subfolders = ((try? fileManager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent).sorted()
        var existingSeason: String?
        if subfolders.contains(seasonName) {
            existingSeason = seasonName
        } else {
            let matches = subfolders.filter { EpisodeNameParser.season(ofFolder: $0) == season }
            if matches.count > 1 {
                return failed("Several folders for season \(season) in \"\(folder.lastPathComponent)\": "
                              + matches.joined(separator: ", ") + ". Use Rename Library to sort them out.")
            }
            existingSeason = matches.first
        }
        var renames: [RenameOperation] = []
        if let existingSeason, existingSeason != seasonName {
            renames.append(RenameOperation(source: Self.clean(folder.appendingPathComponent(existingSeason)),
                                           destination: Self.clean(folder.appendingPathComponent(seasonName))))
        }
        var seriesFolder = folder
        let isRoot = seriesRoots.contains { Self.clean($0).path == folder.path } || LibraryRenamer.isVolumeRoot(folder)
        if let tvdbID, !isRoot {
            let wanted = Self.clean(folder.deletingLastPathComponent()
                .appendingPathComponent(Self.seriesFolderName(name: series, year: year, tvdbID: tvdbID)))
            if wanted.lastPathComponent != folder.lastPathComponent {
                if fileManager.fileExists(atPath: wanted.path), !Renamer.isCaseOnlyRename(from: folder, to: wanted) {
                    return failed("\"\(wanted.lastPathComponent)\" already exists next to \"\(folder.lastPathComponent)\": "
                                  + "folders are not merged. Use Rename Library to sort them out.")
                }
                renames.append(RenameOperation(source: folder, destination: wanted))
                seriesFolder = wanted
            }
        }
        let oldTarget = Self.clean(folder.appendingPathComponent(existingSeason ?? seasonName))
        let target = Self.clean(seriesFolder.appendingPathComponent(seasonName))
        let operations = FilePlanner.operations(for: file, name: name, in: target, fileManager: fileManager)
        if !renames.isEmpty {
            // The renamed folders do not exist yet: look for a file of the same name where it is today.
            for operation in operations {
                let today = oldTarget.appendingPathComponent(operation.destination.lastPathComponent)
                if fileManager.fileExists(atPath: today.path) {
                    return failed("\(today.lastPathComponent) is already in \"\(folder.lastPathComponent)/\(oldTarget.lastPathComponent)\"")
                }
            }
        }
        return Placement(operations: operations, folder: target,
                         newFolders: existingSeason == nil ? [target] : [], problem: nil, folderRenames: renames)
    }

    public func placeMovie(file: URL, name: String, folderName: String,
                           fileManager: FileManager = .default) -> Placement {
        guard let movieRoot, fileManager.fileExists(atPath: movieRoot.path) else {
            return Placement(operations: [], folder: file.deletingLastPathComponent(), newFolders: [],
                             problem: "The movie folder isn't available. Is the library volume mounted?")
        }
        let target = Self.clean(movieRoot.appendingPathComponent(Self.safeComponent(folderName)))
        return Placement(operations: FilePlanner.operations(for: file, name: name, in: target, fileManager: fileManager),
                         folder: target, newFolders: Self.missingFolders(target, fileManager), problem: nil)
    }

    static func missingFolders(_ folder: URL, _ fileManager: FileManager) -> [URL] {
        var missing: [URL] = []
        var current = folder.standardizedFileURL
        while !fileManager.fileExists(atPath: current.path), current.path != "/" {
            missing.insert(current, at: 0)
            current = current.deletingLastPathComponent()
        }
        return missing
    }
}
