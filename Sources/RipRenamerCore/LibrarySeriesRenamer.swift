import Foundation

/// What an episode file name in the library says: the episode code and the release details.
public struct ParsedEpisodeName: Equatable, Sendable {
    public var season: Int?
    public var episode: Int?
    /// Last episode of a double episode ("S01E01E02").
    public var endEpisode: Int?
    /// Words after the episode code, before the quality part: usually the old episode title.
    public var titleHint: String?
    public var source: String?
    public var remux = false
    /// The name marks an encode (DVDRip, x264…), not the untouched disc stream.
    public var encoded = false
    public var group: String?

    public init(season: Int? = nil, episode: Int? = nil, endEpisode: Int? = nil, titleHint: String? = nil,
                source: String? = nil, remux: Bool = false, encoded: Bool = false, group: String? = nil) {
        self.season = season
        self.episode = episode
        self.endEpisode = endEpisode
        self.titleHint = titleHint
        self.source = source
        self.remux = remux
        self.encoded = encoded
        self.group = group
    }
}

public enum EpisodeNameParser {
    /// "S01E02", "s1e2", "S01E01E02", "S01E01-E02", "S01E01-02" and "1x07", "1x07-08".
    public static func parse(_ raw: String) -> ParsedEpisodeName {
        var result = ParsedEpisodeName()
        var text = raw.precomposedStringWithCanonicalMapping
        let isScene = !text.contains(" ") && text.filter { $0 == "." }.count >= 2
        if isScene, let dash = text.lastIndex(of: "-") {
            let tail = String(text[text.index(after: dash)...])
            if MovieNameParser.isGroup(tail) {
                result.group = tail
                text = String(text[..<dash])
            }
        }
        let patterns = [#"(?<![A-Za-z0-9])s(\d{1,3})[ ._-]?e(\d{1,4})(?:-?e(\d{1,4})|-(\d{1,4})(?![\dp]))?"#,
                        #"(?<![\dA-Za-z])(\d{1,2})x(\d{2,3})(?:-(\d{2,3}))?(?![\dp])"#]
        var rest = ""
        for pattern in patterns {
            guard let match = MovieNameParser.firstMatch(pattern, in: text) else { continue }
            result.season = Int(match.groups[0])
            result.episode = Int(match.groups[1])
            let end = match.groups.dropFirst(2).compactMap { Int($0) }.first
            if let end, let episode = result.episode, end > episode { result.endEpisode = end }
            rest = String(text[match.range.upperBound...])
            break
        }
        let after = MovieNameParser.tokens(rest)
        let words = after.prefix { !MovieNameParser.qualityWords.contains($0.lowercased()) && !MovieNameParser.resolution($0) }
            .filter { $0 != "-" }
        if !words.isEmpty { result.titleHint = words.joined(separator: " ") }
        (result.source, result.remux) = MovieNameParser.source(in: " " + after.joined(separator: " ") + " ")
        result.encoded = MovieNameParser.isEncode(" " + after.joined(separator: " ") + " ")
        return result
    }

    /// Season of a folder name: "Season 1", "Staffel 01", "Series 2", "S02", "Doctor Who - Staffel 3",
    /// "Specials" (0). Nil for other folders.
    public static func season(ofFolder name: String) -> Int? {
        let text = name.trimmingCharacters(in: .whitespaces)
        if text.range(of: #"^specials?$"#, options: [.regularExpression, .caseInsensitive]) != nil { return 0 }
        if let match = MovieNameParser.firstMatch(#"^s(\d{1,3})$"#, in: text) { return Int(match.groups[0]) }
        if let match = MovieNameParser.firstMatch(#"(?:^|[ ._-])(?:season|staffel|series|serie)[ ._-]*(\d{1,3})$"#, in: text) {
            return Int(match.groups[0])
        }
        return nil
    }

    /// The usual season folder name: "Season 1", "Specials" for season 0.
    public static func seasonFolderName(_ season: Int) -> String { season == 0 ? "Specials" : "Season \(season)" }

    /// "Doctor Who (2005) [tvdbid-78804]" → name, year, TheTVDB ID.
    public static func series(folder raw: String) -> (name: String, year: Int?, tvdbID: Int?) {
        var text = raw.precomposedStringWithCanonicalMapping
        var id: Int?
        if let match = MovieNameParser.firstMatch(#"[\[{(]\s*tvdb(?:id)?[-= ](\d+)\s*[\]})]"#, in: text) {
            id = Int(match.groups[0])
            text.removeSubrange(match.range)
        }
        text = text.replacingOccurrences(of: #"[\[{]\s*(?:imdb|tmdb)(?:id)?[-= ][^\]}]*[\]}]"#, with: " ",
                                         options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        let (name, year) = SeriesMatcher.splitYear(text)
        return (name.trimmingCharacters(in: .whitespaces), year, id)
    }
}

/// One series folder of the library and what TheTVDB says about it.
public struct LibrarySeries: Identifiable, Sendable, Equatable {
    public var id: URL { folder }
    public var folder: URL
    /// False when only a season of it was chosen: then the series folder keeps its name.
    public var renameFolder: Bool
    public var name: String
    public var year: Int?
    public var tvdbID: Int?
    public var candidates: [SeriesCandidate] = []
    public var selectedID: Int?
    public var confidence: Double = 0
    public var notes: [String] = []
    /// Episodes per season in the order the library uses.
    public var episodes: [Int: [EpisodeInfo]] = [:]
    /// Why a season uses its order, and seasons whose order is not clear.
    public var orderNotes: [Int: String] = [:]
    public var unsureSeasons: Set<Int> = []
    /// Episode titles per TheTVDB language ("deu", "eng") by episode ID. Each file gets its title in the
    /// language of its own audio, as when it was ripped, even when the series mixes German and English files.
    public var titles: [String: [Int: String]] = [:]
    /// Title language the user chose for this series ("eng", "deu"): then every file gets its title in it.
    public var titleLanguage: String?
    public var skipped = false

    public init(folder: URL, renameFolder: Bool, name: String, year: Int?, tvdbID: Int?) {
        self.folder = folder
        self.renameFolder = renameFolder
        self.name = name
        self.year = year
        self.tvdbID = tvdbID
    }

    public var selected: SeriesCandidate? { candidates.first { $0.id == selectedID } }
}

/// One row of the series preview: the series folder, a season folder or an episode file.
public struct LibraryEntry: Identifiable, Sendable, Equatable {
    public enum Kind: Int, Sendable, Comparable {
        case episode, season, series
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public var id: URL { url }
    public var kind: Kind
    public var url: URL
    /// The series folder the row belongs to.
    public var seriesFolder: URL
    /// Season of a season folder, or the folder an episode lies in.
    public var folderSeason: Int?
    public var parsed = ParsedEpisodeName()
    public var info: MediaInfo?
    public var sourceOverride: String?
    public var remuxOverride: Bool?
    public var tagOverride: ReleaseTagChoice?
    public var skipped = false
    public var include: Bool?

    // Filled in by LibrarySeriesRenamer.plan.
    public var newName: String?
    public var operations: [RenameOperation] = []
    public var status: LibraryMovie.Status = .check
    public var problems: [String] = []
    public var confidence: Double = 0

    public init(kind: Kind, url: URL, seriesFolder: URL, folderSeason: Int? = nil, parsed: ParsedEpisodeName = ParsedEpisodeName()) {
        self.kind = kind
        self.url = url
        self.seriesFolder = seriesFolder
        self.folderSeason = folderSeason
        self.parsed = parsed
    }

    public var effectiveSource: String? { sourceOverride ?? parsed.source }
    public func effectiveRemux(_ builder: SceneNameBuilder) -> Bool {
        MovieNameParser.remux(override: remuxOverride, source: effectiveSource, parsed: parsed.remux,
                              encoded: parsed.encoded, group: parsed.group, builder: builder)
    }

    public var willRename: Bool {
        switch status {
        case .rename: return include ?? true
        case .check: return include ?? false
        case .unchanged, .conflict, .skipped: return false
        }
    }
}

public enum LibrarySeriesRenamer {
    // MARK: - Finding series

    /// Episode files in a folder: videos that are no bonus material.
    static func videos(in folder: URL, fileManager: FileManager) -> [URL] {
        LibraryRenamer.mainVideos(in: folder, fileManager: fileManager)
    }

    /// True if the folder looks like a series: season folders or episode files in it.
    static func isSeriesFolder(_ folder: URL, fileManager: FileManager) -> Bool {
        let subs = LibraryRenamer.subfolders(of: folder, fileManager: fileManager)
        if subs.contains(where: { EpisodeNameParser.season(ofFolder: $0.lastPathComponent) != nil }) { return true }
        return videos(in: folder, fileManager: fileManager).contains {
            EpisodeNameParser.parse($0.deletingPathExtension().lastPathComponent).episode != nil
        }
    }

    /// Share of the videos below a folder (three levels) whose names carry an episode code.
    public static func episodeShare(below root: URL, fileManager: FileManager = .default) -> Double {
        var total = 0, episodes = 0
        func walk(_ folder: URL, depth: Int) {
            for video in videos(in: folder, fileManager: fileManager) {
                total += 1
                if EpisodeNameParser.parse(video.deletingPathExtension().lastPathComponent).episode != nil { episodes += 1 }
            }
            guard depth < 3 else { return }
            for sub in LibraryRenamer.subfolders(of: folder, fileManager: fileManager) { walk(sub, depth: depth + 1) }
        }
        walk(root, depth: 0)
        return total == 0 ? 0 : Double(episodes) / Double(total)
    }

    /// The series and rows below a chosen folder, which may be a folder of series, one series or one season.
    /// `protected` are library roots from Settings: they are never renamed, even when they hold stray episodes.
    public static func discover(root: URL, protected: [URL] = [],
                                fileManager: FileManager = .default) -> (series: [LibrarySeries], entries: [LibraryEntry]) {
        let isProtected = protected.contains { LibraryRenamer.key($0) == LibraryRenamer.key(root) }
        var series: [LibrarySeries] = []
        var entries: [LibraryEntry] = []

        func add(seriesFolder: URL, renameFolder: Bool, seasons: [URL]) {
            let parsed = EpisodeNameParser.series(folder: seriesFolder.lastPathComponent)
            series.append(LibrarySeries(folder: seriesFolder, renameFolder: renameFolder,
                                        name: parsed.name, year: parsed.year, tvdbID: parsed.tvdbID))
            if renameFolder {
                entries.append(LibraryEntry(kind: .series, url: seriesFolder, seriesFolder: seriesFolder))
            }
            for season in seasons {
                let number = EpisodeNameParser.season(ofFolder: season.lastPathComponent)
                entries.append(LibraryEntry(kind: .season, url: season, seriesFolder: seriesFolder, folderSeason: number))
                for video in videos(in: season, fileManager: fileManager) {
                    entries.append(LibraryEntry(kind: .episode, url: video, seriesFolder: seriesFolder, folderSeason: number,
                                                parsed: EpisodeNameParser.parse(video.deletingPathExtension().lastPathComponent)))
                }
            }
        }

        func seasonFolders(of folder: URL) -> [URL] {
            LibraryRenamer.subfolders(of: folder, fileManager: fileManager)
                .filter { EpisodeNameParser.season(ofFolder: $0.lastPathComponent) != nil }
        }

        func addSeries(_ folder: URL, renameFolder: Bool) {
            add(seriesFolder: folder, renameFolder: renameFolder, seasons: seasonFolders(of: folder))
            for video in videos(in: folder, fileManager: fileManager) {
                entries.append(LibraryEntry(kind: .episode, url: video, seriesFolder: folder,
                                            parsed: EpisodeNameParser.parse(video.deletingPathExtension().lastPathComponent)))
            }
        }

        if EpisodeNameParser.season(ofFolder: root.lastPathComponent) != nil {
            // One season: its series folder keeps its name.
            add(seriesFolder: root.deletingLastPathComponent(), renameFolder: false, seasons: [root])
        } else if isSeriesFolder(root, fileManager: fileManager) {
            addSeries(root, renameFolder: !LibraryRenamer.isVolumeRoot(root) && !isProtected)
        } else {
            for sub in LibraryRenamer.subfolders(of: root, fileManager: fileManager)
            where isSeriesFolder(sub, fileManager: fileManager) {
                addSeries(sub, renameFolder: true)
            }
        }
        return (series, entries)
    }

    // MARK: - Recognition

    /// Finds the series on TheTVDB: the "[tvdbid-N]" of the folder or a remembered choice wins, else a search.
    public static func recognize(_ series: LibrarySeries, rememberedID: Int?,
                                 database: SeriesDatabase) async throws -> LibrarySeries {
        var series = series
        series.notes = []
        let wanted = series.tvdbID ?? rememberedID
        /// The ID is known but TheTVDB's search did not list it: name and year can only come from the folder.
        func fromFolder(_ id: Int) {
            series.candidates.insert(SeriesCandidate(id: id, name: series.name, year: series.year, score: 0.5), at: 0)
            series.notes.append("Name and year taken from the folder: TheTVDB's search didn't list ID \(id)")
        }
        do {
            let candidates = try await SeriesMatcher.match(query: series.name, year: series.year, database: database)
            series.candidates = candidates
            if let wanted {
                series.selectedID = wanted
                if candidates.contains(where: { $0.id == wanted }) {
                    series.confidence = 1
                } else {
                    fromFolder(wanted)
                    series.confidence = 0.5
                }
            } else {
                series.selectedID = candidates.first?.id
                series.confidence = SeriesMatcher.confidence(candidates)
                if candidates.isEmpty { series.notes.append("No TheTVDB match for \"\(series.name)\"") }
            }
        } catch let error as TVDBError where error == .invalidKey || error == .missingKey {
            throw error
        } catch {
            series.notes.append(error.localizedDescription)
            if let wanted {
                series.candidates = []
                fromFolder(wanted)
                series.selectedID = wanted
                series.confidence = 0.5
            }
        }
        return series
    }

    /// Which numbering a season of the library follows. The user's setting wins, then a remembered choice
    /// ("dvd", "default" or "season:N"); otherwise the files decide: an episode number only one order has,
    /// or old titles in the names that fit one order better. Unclear seasons use the aired order and are marked.
    public static func chooseOrder(season: Int, files: [ParsedEpisodeName], setting: EpisodeOrder, remembered: String?,
                                   aired: [EpisodeInfo], dvd: [EpisodeInfo]?,
                                   otherTitles: [Int: [String]] = [:]) -> (episodes: [EpisodeInfo], note: String?, unsure: Bool) {
        if setting == .dvd, let dvd { return (dvd, "Episode order: DVD (Settings)", false) }
        if setting == .aired { return (aired, nil, false) }
        if let remembered {
            if remembered == "dvd", let dvd { return (dvd, "Episode order: DVD (remembered)", false) }
            if remembered == "default" { return (aired, nil, false) }
            if remembered.hasPrefix("season:"), let source = Int(remembered.dropFirst("season:".count)) {
                return (OrderDetector.shifted(aired, source: source, target: season),
                        "Season \(season) holds TheTVDB's season \(source) (remembered)", false)
            }
        }
        guard let dvd, OrderDetector.numberingDiffers(aired: aired, dvd: dvd, season: season) else { return (aired, nil, false) }
        let numbers = files.compactMap { $0.endEpisode ?? $0.episode }
        let top = numbers.max() ?? 0
        let airedCount = aired.filter { $0.season == season }.count
        let dvdCount = dvd.filter { $0.season == season }.count
        if top > airedCount, top <= dvdCount {
            return (dvd, "Episode order: DVD, the library has episode \(top) of season \(season)", false)
        }
        if top > dvdCount, top <= airedCount {
            return (aired, "Episode order: aired, the library has episode \(top) of season \(season)", false)
        }
        func hits(_ list: [EpisodeInfo]) -> Int {
            files.filter { file in
                guard let hint = file.titleHint, let number = file.episode,
                      let episode = list.first(where: { $0.season == season && $0.number == number }) else { return false }
                return (episode.allNames + (otherTitles[episode.id] ?? [])).contains { MovieMatcher.similarity(hint, $0) >= 0.6 }
            }.count
        }
        let airedHits = hits(aired), dvdHits = hits(dvd)
        if dvdHits > airedHits { return (dvd, "Episode order: DVD, the titles in the names fit it", false) }
        if airedHits > dvdHits { return (aired, "Episode order: aired, the titles in the names fit it", false) }
        return (aired, "Aired and DVD numbering differ for season \(season); used aired", true)
    }

    // MARK: - Planning

    public static func seriesFolderName(_ candidate: SeriesCandidate) -> String {
        let name = SeriesMatcher.splitYear(candidate.name).0
        let base = candidate.year.map { "\(name) (\($0))" } ?? name
        return LibraryPlacer.safeComponent(base) + " [tvdbid-\(candidate.id)]"
    }

    /// New names, operations and status for all rows; rows whose target exists or collides are blocked alone.
    public static func plan(series: [LibrarySeries], entries: [LibraryEntry], builder: SceneNameBuilder,
                            fileManager: FileManager = .default) -> [LibraryEntry] {
        let byFolder = Dictionary(series.map { (LibraryRenamer.key($0.folder), $0) }, uniquingKeysWith: { a, _ in a })
        var result = entries.map { entry -> LibraryEntry in
            planOne(entry, series: byFolder[LibraryRenamer.key(entry.seriesFolder)], builder: builder, fileManager: fileManager)
        }

        var targets: [String: [Int]] = [:]
        var sources: [String: Int] = [:]
        for (index, entry) in result.enumerated() {
            for op in entry.operations {
                targets[LibraryRenamer.key(op.destination), default: []].append(index)
                sources[LibraryRenamer.key(op.source)] = index
            }
        }
        for (index, entry) in result.enumerated() where !entry.operations.isEmpty {
            var problems: [String] = []
            for op in entry.operations {
                let target = LibraryRenamer.key(op.destination)
                if (targets[target] ?? []).count > 1 {
                    problems.append(entry.kind == .episode ? "Another file would get the same name: \(op.destination.lastPathComponent)"
                                                           : "Another folder would get the same name: \(op.destination.lastPathComponent)")
                } else if let other = sources[target], other != index {
                    problems.append("Would take the current name of another item: \(op.destination.lastPathComponent)")
                } else if Renamer.isDirectory(op.source, fileManager: fileManager),
                          Renamer.crossesVolumes(op, fileManager: fileManager) {
                    problems.append("Folder would leave its volume: \(op.source.lastPathComponent)")
                } else if fileManager.fileExists(atPath: op.destination.path),
                          !Renamer.isCaseOnlyRename(from: op.source, to: op.destination) {
                    problems.append("Already exists, not merged or overwritten: \(op.destination.lastPathComponent)")
                }
            }
            if !problems.isEmpty {
                result[index].status = .conflict
                result[index].problems += problems
            }
        }
        return result
    }

    /// Plans one row without the collision check against the others; `plan` does the full pass.
    public static func planOne(_ entry: LibraryEntry, series: LibrarySeries?, builder: SceneNameBuilder,
                               fileManager: FileManager = .default) -> LibraryEntry {
        var entry = entry
        entry.newName = nil
        entry.operations = []
        entry.problems = []
        entry.confidence = series?.confidence ?? 0
        if entry.skipped || series?.skipped == true {
            entry.status = .skipped
            return entry
        }
        func finish(_ newName: String, sure: Bool) {
            entry.newName = newName
            if entry.url.lastPathComponent.precomposedStringWithCanonicalMapping != newName.precomposedStringWithCanonicalMapping {
                entry.operations = [RenameOperation(
                    source: entry.url,
                    destination: entry.url.deletingLastPathComponent()
                        .appendingPathComponent(newName, isDirectory: entry.kind != .episode))]
            }
            entry.status = entry.operations.isEmpty ? .unchanged : (sure ? .rename : .check)
        }

        switch entry.kind {
        case .season:
            guard let season = entry.folderSeason else { entry.status = .unchanged; return entry }
            finish(EpisodeNameParser.seasonFolderName(season), sure: true)
            return entry

        case .series:
            guard let series, let candidate = series.selected else {
                entry.status = .check
                entry.problems = series?.notes.nilIfEmpty ?? ["Series not recognized"]
                return entry
            }
            let sure = series.confidence >= Classifier.askThreshold
            if !sure { entry.problems.append("Unsure series match (\(Int((series.confidence * 100).rounded())) %)") }
            finish(seriesFolderName(candidate), sure: sure)
            return entry

        case .episode:
            guard let series, let candidate = series.selected else {
                entry.status = .check
                entry.problems = series?.notes.nilIfEmpty ?? ["Series not recognized"]
                return entry
            }
            guard let season = entry.parsed.season, let number = entry.parsed.episode else {
                entry.status = .check
                entry.problems.append("No episode number in the name")
                return entry
            }
            guard let info = entry.info else {
                entry.status = .check
                entry.problems.append("The file could not be read")
                return entry
            }
            var sure = series.confidence >= Classifier.askThreshold
            if !sure { entry.problems.append("Unsure series match (\(Int((series.confidence * 100).rounded())) %)") }
            if let folderSeason = entry.folderSeason, folderSeason != season {
                entry.problems.append("The name says season \(season), the folder season \(folderSeason)")
                sure = false
            }
            if series.unsureSeasons.contains(season) {
                entry.problems.append(series.orderNotes[season] ?? "Episode order not clear")
                sure = false
            }
            let list = series.episodes[season] ?? []
            guard let episode = list.first(where: { $0.season == season && $0.number == number }) else {
                entry.status = .check
                entry.problems.append(String(format: "No episode S%02dE%02d on TheTVDB", season, number))
                return entry
            }
            var second: EpisodeInfo?
            if let last = entry.parsed.endEpisode {
                if let found = list.first(where: { $0.season == season && $0.number == last }) {
                    second = found
                } else {
                    entry.problems.append(String(format: "No episode S%02dE%02d on TheTVDB", season, last))
                    sure = false
                }
            }

            var quality = Quality(info)
            if let source = entry.effectiveSource {
                quality.source = source
            } else {
                entry.problems.append("Source not in the old name: assumed \(quality.source)" + (entry.effectiveRemux(builder) ? " REMUX" : ""))
                sure = false
            }
            var builder = builder
            if !entry.effectiveRemux(builder) { builder.remuxToken = "" }
            LibraryRenamer.applyTag(entry.tagOverride, group: entry.parsed.group, to: &builder)
            // The title in the language chosen for the series, else in the one of this file's audio,
            // the same choice the rip flow makes.
            let title = series.titles[SeriesMatcher.language(for: Quality(info), chosen: series.titleLanguage)]?[episode.id]
            let name = builder.episodeName(series: candidate, episode: episode, second: second, title: title,
                                           edition: Edition.ofEpisode(fileName: entry.url.lastPathComponent, title: title ?? episode.name),
                                           quality: quality)
            let ext = entry.url.pathExtension
            entry.newName = name + (ext.isEmpty ? "" : "." + ext)
            entry.operations = FilePlanner.operations(for: entry.url, name: name, in: entry.url.deletingLastPathComponent(),
                                                      fileManager: fileManager)
                .filter { !LibraryRenamer.samePath($0.source, $0.destination) }
            entry.status = entry.operations.isEmpty ? .unchanged : (sure ? .rename : .check)
            return entry
        }
    }

    /// Operations of the checked rows: all files first, then season folders, then series folders,
    /// so every path is still valid when its turn comes. Undo runs them backwards.
    public static func operations(_ entries: [LibraryEntry]) -> [RenameOperation] {
        entries.filter(\.willRename).sorted { $0.kind < $1.kind }.flatMap(\.operations)
    }

    // MARK: - Report

    public static func report(series: [LibrarySeries], entries: [LibraryEntry], root: URL?) -> String {
        var lines = ["RipRenamer – Rename Library preview (series)"]
        if let root { lines.append("Folder: \(root.path)") }
        let counts = [LibraryMovie.Status.rename, .check, .conflict, .unchanged, .skipped].map { status in
            "\(entries.filter { $0.status == status }.count) \(status.rawValue)"
        }
        lines.append("Rows: \(entries.count) (" + counts.joined(separator: ", ") + ")")
        for show in series {
            lines.append("")
            lines.append("SERIES \(show.folder.lastPathComponent)")
            if let candidate = show.selected {
                lines.append("    TheTVDB \(candidate.id): \(candidate.name)" + (candidate.year.map { " (\($0))" } ?? "")
                             + " – \(Int((show.confidence * 100).rounded())) %")
            }
            for note in show.notes { lines.append("    note: \(note)") }
            for (season, note) in show.orderNotes.sorted(by: { $0.key < $1.key }) { lines.append("    S\(season): \(note)") }
            for entry in entries where LibraryRenamer.key(entry.seriesFolder) == LibraryRenamer.key(show.folder) {
                let mark = entry.willRename ? "[x]" : "[ ]"
                let relative = root.map { LibraryRenamer.relativePath(entry.url, to: $0) } ?? entry.url.lastPathComponent
                lines.append("  \(mark) \(entry.status.rawValue.uppercased()): \(relative.isEmpty ? entry.url.lastPathComponent : relative)")
                if let new = entry.newName, new != entry.url.lastPathComponent { lines.append("        → \(new)") }
                let manual = [entry.sourceOverride.map { $0.isEmpty ? "no source" : "source \($0)" },
                              entry.remuxOverride.map { $0 ? "REMUX" : "no REMUX" },
                              entry.tagOverride.map { "tag: \($0.label)" }].compactMap { $0 }
                if !manual.isEmpty { lines.append("        set by hand: " + manual.joined(separator: ", ")) }
                for problem in entry.problems { lines.append("        note: \(problem)") }
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension Array {
    var nilIfEmpty: [Element]? { isEmpty ? nil : self }
}
