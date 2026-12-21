import Foundation

/// What an existing movie name in the library says about the movie.
public struct ParsedMovieName: Equatable, Sendable {
    public var title: String = ""
    public var year: Int?
    public var tmdbID: Int?
    /// Scene token, e.g. "Extended" or "Directors.Cut".
    public var edition: String?
    /// Scene token, e.g. "BluRay", "UHD.BluRay", "DVD", "WEB-DL"; nil when the name does not say.
    public var source: String?
    public var remux = false
    /// The name marks an encode (DVDRip, BDRip, x264, XviD…), not the untouched disc stream.
    public var encoded = false
    /// Release group at the end of a scene name ("SPARKS" in "...x264-SPARKS"), without the dash.
    public var group: String?

    public init(title: String = "", year: Int? = nil, tmdbID: Int? = nil, edition: String? = nil,
                source: String? = nil, remux: Bool = false, encoded: Bool = false, group: String? = nil) {
        self.title = title
        self.year = year
        self.tmdbID = tmdbID
        self.edition = edition
        self.source = source
        self.remux = remux
        self.encoded = encoded
        self.group = group
    }
}

/// Reads scene names ("The.Matrix.1999.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe")
/// and media center names ("The Matrix (1999) [tmdbid-603]").
public enum MovieNameParser {
    /// Words that end a scene name after a dash but are no release group ("DTS-HD", "WEB-DL").
    static let notGroups: Set<String> = [
        "hd", "ma", "dl", "x", "es", "hr", "dts", "hdr", "dv", "audio", "rip", "web", "ray", "ac3", "aac",
        "eac3", "atmos", "truehd", "dd", "ddp", "hevc", "avc", "x264", "x265", "h264", "h265", "remux",
        "bluray", "dvd", "uhd", "german", "english", "multi", "subbed", "dubbed", "ld", "md", "proper",
        "repack", "internal", "cut", "edition", "version", "sample", "trailer"
    ]

    /// Tokens that belong to the quality or language part of a scene name.
    static let qualityWords: Set<String> = [
        "german", "english", "dl", "multi", "bluray", "blu-ray", "bdrip", "brrip", "bdremux", "remux", "dvd",
        "dvdrip", "dvdr", "web", "web-dl", "webrip", "hdtv", "uhd", "4k", "x264", "x265", "h264", "h265",
        "avc", "hevc", "xvid", "divx", "dts", "dts-hd", "ac3", "aac", "truehd", "atmos", "hdr", "hdr10",
        "dv", "10bit", "proper", "repack", "internal", "subbed", "dubbed", "complete", "pal", "ntsc"
    ]

    /// Words of a cut or edition, which may follow the year.
    static let editionWords: Set<String> = [
        "extended", "unrated", "uncut", "theatrical", "remastered", "directors", "director's", "dc",
        "special", "ultimate", "final", "imax", "kinofassung", "criterion", "limited", "-"
    ]

    public static func parse(_ raw: String) -> ParsedMovieName {
        var result = ParsedMovieName()
        var text = raw.precomposedStringWithCanonicalMapping

        if let match = firstMatch(#"[\[{(]\s*tmdb(?:id)?[-= ](\d+)\s*[\]})]"#, in: text) {
            result.tmdbID = Int(match.groups[0])
            text.removeSubrange(match.range)
        }
        text = text.replacingOccurrences(of: #"[\[{]\s*(?:imdb|tvdb)(?:id)?[-= ][^\]}]*[\]}]"#, with: " ",
                                         options: [.regularExpression, .caseInsensitive])
        var plexEdition: String?
        if let match = firstMatch(#"\{edition-([^}]*)\}"#, in: text) {
            plexEdition = match.groups[0].trimmingCharacters(in: .whitespaces)
            text.removeSubrange(match.range)
        }
        text = text.trimmingCharacters(in: .whitespaces)

        let isScene = !text.contains(" ") && text.filter { $0 == "." }.count >= 2
        if isScene, let dash = text.lastIndex(of: "-") {
            let tail = String(text[text.index(after: dash)...])
            if isGroup(tail) {
                result.group = tail
                text = String(text[..<dash])
            }
        }

        var titleText: String
        var after: [String]
        if let match = lastMatch(#"\((\d{4})\)"#, in: text), let year = Int(match.groups[0]), plausibleYear(year),
           !text[..<match.range.lowerBound].trimmingCharacters(in: .whitespaces).isEmpty {
            // "Name (1999)": everything before the brackets is the title.
            result.year = year
            titleText = String(text[..<match.range.lowerBound])
            after = tokens(String(text[match.range.upperBound...]))
        } else {
            let all = tokens(text)
            if let index = yearIndex(all) {
                result.year = Int(all[index])
                titleText = all[..<index].joined(separator: " ")
                after = Array(all[(index + 1)...])
            } else {
                let end = all.indices.dropFirst().first { qualityWords.contains(all[$0].lowercased())
                    || resolution(all[$0]) } ?? all.count
                titleText = all[..<end].joined(separator: " ")
                after = Array(all[end...])
            }
        }
        result.title = titleText.trimmingCharacters(in: CharacterSet(charactersIn: " -_."))
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)

        let afterText = " " + after.joined(separator: " ") + " "
        if let plexEdition, !plexEdition.isEmpty {
            result.edition = Edition.detect(in: plexEdition) ?? SceneNameBuilder.sceneTitle(plexEdition)
        } else {
            // Any words between the year and the quality part are the edition, also own ones
            // like "Grindhouse" or "35mm.Scan"; known edition words elsewhere count too.
            let words = after.prefix { !qualityWords.contains($0.lowercased()) && !resolution($0) }
                .filter { $0 != "-" }
            let free = SceneNameBuilder.sceneTitle(words.joined(separator: " "))
            result.edition = free.isEmpty ? Edition.detect(in: afterText) : free
        }
        (result.source, result.remux) = source(in: afterText)
        result.encoded = isEncode(afterText)
        return result
    }

    static func isEncode(_ text: String) -> Bool {
        text.range(of: #"\b(dvd|bd|br)rip\b|\bx26[45]\b|\bxvid\b|\bdivx\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    static let discSources: Set<String> = ["DVD", "BluRay", "UHD.BluRay", "HD.DVD"]

    /// REMUX for a library file. Without a choice by hand: what the old name says, and also for the user's
    /// own rips (no group or the own tag) from a disc whose name marks no encode, because the rip flow
    /// always names those REMUX. Someone else's release keeps what its name says.
    public static func remux(override: Bool?, source: String?, parsed remux: Bool, encoded: Bool,
                             group: String?, builder: SceneNameBuilder) -> Bool {
        // No source in the name (set by hand): no REMUX either.
        if source?.isEmpty == true { return false }
        if let override { return override }
        guard let source else { return true }
        let own = group.map { LibraryRenamer.isOwnTag($0, builder: builder) } ?? true
        return remux || (own && !encoded && discSources.contains(source))
    }

    /// Combines what the file name and its folder say. The file name wins, the folder fills gaps.
    public static func parse(file: String, folder: String?) -> ParsedMovieName {
        var result = parse(file)
        guard let folder else { return result }
        let other = parse(folder)
        if result.tmdbID == nil { result.tmdbID = other.tmdbID }
        if result.title.isEmpty || (result.year == nil && other.year != nil) {
            result.title = other.title
            result.year = other.year
        }
        if result.edition == nil { result.edition = other.edition }
        if result.source == nil {
            result.source = other.source
            result.remux = result.remux || other.remux
            result.encoded = result.encoded || other.encoded
        }
        if result.group == nil { result.group = other.group }
        return result
    }

    static func isGroup(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 20,
              text.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }),
              !text.allSatisfy(\.isNumber) else { return false }
        return !notGroups.contains(text.lowercased())
    }

    static func plausibleYear(_ year: Int) -> Bool { (1900...2099).contains(year) }

    static func resolution(_ token: String) -> Bool {
        token.range(of: #"^\d{3,4}[pi]$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { " ._()[]{}".contains($0) }).map(String.init)
    }

    /// The year: the last 4-digit year (not the first word) that is followed by a quality or edition word,
    /// or ends the name. "Blade.Runner.2049.2017.German" → 2017, "1917.2019.German" → 2019.
    static func yearIndex(_ tokens: [String]) -> Int? {
        let years = tokens.indices.dropFirst().filter { index in
            tokens[index].count == 4 && Int(tokens[index]).map(plausibleYear) == true
        }
        let followed = years.filter { index in
            guard index + 1 < tokens.count else { return true }
            let next = tokens[index + 1].lowercased()
            return qualityWords.contains(next) || editionWords.contains(next) || resolution(next)
        }
        return followed.last ?? years.last
    }

    static func source(in text: String) -> (String?, Bool) {
        func has(_ pattern: String) -> Bool {
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let remux = has(#"\b(bd)?remux\b"#)
        let uhd = has(#"\b(uhd|2160p|4k)\b"#)
        if has(#"\bblu-?ray\b|\bbd(rip|remux|25|50|66|100)?\b|\bbrrip\b|\bbdmv\b"#) {
            return (uhd ? "UHD.BluRay" : "BluRay", remux)
        }
        if has(#"\bhd[ -]?dvd\b"#) { return ("HD.DVD", remux) }
        if has(#"\bdvd(rip|r|5|9)?\b"#) { return ("DVD", remux) }
        if has(#"\bweb-?dl\b"#) { return ("WEB-DL", remux) }
        if has(#"\bwebrip\b"#) { return ("WEBRip", remux) }
        if has(#"\bweb\b"#) { return ("WEB", remux) }
        if has(#"\bhdtv\b"#) { return ("HDTV", remux) }
        if has(#"\bvhs(rip)?\b"#) { return ("VHS", remux) }
        if has(#"\blaser-?disc\b"#) { return ("LaserDisc", remux) }
        if remux { return (uhd ? "UHD.BluRay" : "BluRay", true) }
        return (nil, false)
    }

    struct Match {
        var range: Range<String.Index>
        var groups: [String]
    }

    static func matches(_ pattern: String, in text: String) -> [Match] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { result in
            guard let range = Range(result.range, in: text) else { return nil }
            let groups = (1..<result.numberOfRanges).map { index -> String in
                Range(result.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
            return Match(range: range, groups: groups)
        }
    }

    static func firstMatch(_ pattern: String, in text: String) -> Match? { matches(pattern, in: text).first }
    static func lastMatch(_ pattern: String, in text: String) -> Match? { matches(pattern, in: text).last }
}

/// One movie of the library: its main video, the folder it lives in, and what renaming it would do.
public struct LibraryMovie: Identifiable, Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
        case unchanged, rename, check, conflict, skipped
    }

    public var id: URL { video }
    public var video: URL
    /// The movie's own folder, renamed together with the file. Nil for a loose file in the chosen folder.
    public var folder: URL?
    /// Several videos of similar size in the folder (parts, two cuts): nothing is renamed.
    public var multipleVideos = false
    public var parsed: ParsedMovieName
    public var info: MediaInfo?
    public var candidates: [MovieCandidate] = []
    public var selectedID: Int?
    public var confidence: Double = 0
    /// What recognition found out, e.g. "No TMDB match".
    public var notes: [String] = []
    public var skipped = false
    /// Source set by the user (scene form, e.g. "HD.DVD"); "" leaves source and REMUX out of the name,
    /// nil uses the one from the old name.
    public var sourceOverride: String?
    /// REMUX set by the user; nil uses the old name (or REMUX when the source had to be guessed).
    public var remuxOverride: Bool?
    /// Edition set by the user (scene form); "" removes it, nil keeps the one from the old name.
    public var editionOverride: String?
    /// Release group tag set by the user; nil follows the automatic rule.
    public var tagOverride: ReleaseTagChoice?
    /// The user's checkmark; nil means the default (only sure renames are checked).
    public var include: Bool?

    // Filled in by LibraryRenamer.plan.
    public var newFileName: String?
    public var newFolderName: String?
    public var operations: [RenameOperation] = []
    public var status: Status = .check
    /// Why the row needs a look or is blocked.
    public var problems: [String] = []

    public init(video: URL, folder: URL?, parsed: ParsedMovieName, multipleVideos: Bool = false) {
        self.video = video
        self.folder = folder
        self.parsed = parsed
        self.multipleVideos = multipleVideos
    }

    public var selected: MovieCandidate? { candidates.first { $0.id == selectedID } }

    /// Source for the new name, nil when it has to be guessed from the resolution.
    public var effectiveSource: String? { sourceOverride ?? parsed.source }
    public func effectiveRemux(_ builder: SceneNameBuilder) -> Bool {
        MovieNameParser.remux(override: remuxOverride, source: effectiveSource, parsed: parsed.remux,
                              encoded: parsed.encoded, group: parsed.group, builder: builder)
    }
    public var effectiveEdition: String? {
        guard let editionOverride else { return parsed.edition }
        return editionOverride.isEmpty ? nil : editionOverride
    }

    /// Whether Rename includes this movie.
    public var willRename: Bool {
        switch status {
        case .rename: return include ?? true
        case .check: return include ?? false
        case .unchanged, .conflict, .skipped: return false
        }
    }

    public var folderOperation: RenameOperation? {
        guard let folder else { return nil }
        return operations.first { LibraryRenamer.key($0.source) == LibraryRenamer.key(folder) }
    }
}

public enum LibraryRenamer {
    public static let videoExtensions: Set<String> = ["mkv", "mp4", "m4v", "avi", "mov", "ts", "m2ts", "wmv",
                                                      "mpg", "mpeg", "webm"]
    /// Folders inside a movie folder that hold bonus material (Plex/Jellyfin names), never searched.
    static let extraFolders: Set<String> = ["extras", "featurettes", "behind the scenes", "deleted scenes",
                                            "interviews", "scenes", "shorts", "trailers", "other", "others",
                                            "sample", "samples", "bonus", "subs", "subtitles", "bdmv", "video_ts",
                                            "@eadir", "#recycle"]
    static let extraSuffixes = ["-trailer", "-featurette", "-behindthescenes", "-deleted", "-interview",
                                "-scene", "-short", "-other", "-extra", "-sample"]

    /// Video files that are bonus material by name ("...-trailer.mkv", "sample.mkv").
    public static func isExtra(_ url: URL) -> Bool {
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        if extraSuffixes.contains(where: { stem.hasSuffix($0) }) { return true }
        return stem.range(of: #"(^|[ ._-])sample($|[ ._-])"#, options: .regularExpression) != nil
    }

    /// Comparison key for paths: case-insensitive and Unicode-normalized, like APFS by default.
    public static func key(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func samePath(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path.precomposedStringWithCanonicalMapping
            == b.standardizedFileURL.path.precomposedStringWithCanonicalMapping
    }

    // MARK: - Finding movies

    /// The movies in a library folder or in one movie folder. A folder that holds videos is a movie folder;
    /// other folders are searched up to three levels deep (collections). Videos lying directly in a folder
    /// that also has movie folders are loose files: they are renamed, no folder is made for them.
    public static func discover(root: URL, fileManager: FileManager = .default) -> [LibraryMovie] {
        var movieFolders: [URL] = []
        func walk(_ folder: URL, depth: Int) {
            if !mainVideos(in: folder, fileManager: fileManager).isEmpty {
                movieFolders.append(folder)
            } else if depth < 3 {
                for sub in subfolders(of: folder, fileManager: fileManager) { walk(sub, depth: depth + 1) }
            }
        }
        for sub in subfolders(of: root, fileManager: fileManager) { walk(sub, depth: 1) }

        let rootVideos = mainVideos(in: root, fileManager: fileManager)
        // A folder with exactly one movie and no movie folders is that movie's own folder.
        // A flat folder of several videos holds loose files: no folder is renamed then.
        if movieFolders.isEmpty, rootVideos.count == 1, !isVolumeRoot(root) {
            return [movie(in: root, videos: rootVideos)]
        }
        let loose = rootVideos.map { video in
            LibraryMovie(video: video, folder: nil,
                         parsed: MovieNameParser.parse(video.deletingPathExtension().lastPathComponent))
        }
        let folders = movieFolders.map { movie(in: $0, videos: mainVideos(in: $0, fileManager: fileManager)) }
        return (folders + loose).sorted {
            $0.video.path.localizedStandardCompare($1.video.path) == .orderedAscending
        }
    }

    static func isVolumeRoot(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true
    }

    static func movie(in folder: URL, videos: [URL]) -> LibraryMovie {
        let main = videos[0]
        let second = videos.count > 1 ? Renamer.fileSize(videos[1]) : 0
        var movie = LibraryMovie(video: main, folder: folder,
                                 parsed: MovieNameParser.parse(file: main.deletingPathExtension().lastPathComponent,
                                                               folder: folder.lastPathComponent))
        movie.multipleVideos = second > 0 && Double(second) >= Double(Renamer.fileSize(main)) * 0.5
        return movie
    }

    /// Videos directly in a folder that are not bonus material, biggest first.
    static func mainVideos(in folder: URL, fileManager: FileManager) -> [URL] {
        let items = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey],
                                                          options: [.skipsHiddenFiles])) ?? []
        return items.filter { videoExtensions.contains($0.pathExtension.lowercased()) && !isExtra($0)
                              && !Renamer.isDirectory($0, fileManager: fileManager) }
            .sorted { Renamer.fileSize($0) > Renamer.fileSize($1) }
    }

    static func subfolders(of folder: URL, fileManager: FileManager) -> [URL] {
        let items = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
        return items.filter { Renamer.isDirectory($0, fileManager: fileManager)
                              && !extraFolders.contains($0.lastPathComponent.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // MARK: - Recognition

    public typealias Probe = @Sendable (URL) async throws -> MediaInfo

    /// Reads the file's tracks and finds the movie on TMDB: by the "[tmdbid-N]" in the name when there is one,
    /// otherwise by title and year, with the runtime as a check. Throws only for a missing or invalid TMDB key.
    public static func recognize(_ movie: LibraryMovie, probe: Probe, database: MovieDatabase) async throws -> LibraryMovie {
        var movie = movie
        movie.notes = []
        movie.candidates = []
        movie.selectedID = nil
        movie.confidence = 0
        do {
            movie.info = try await probe(movie.video)
        } catch {
            movie.notes.append("Could not read the file: \(error.localizedDescription)")
        }
        let language = MovieMatcher.language(for: movie.info.map(Quality.init))

        if let id = movie.parsed.tmdbID {
            do {
                let details = try await database.movieDetails(id: id, language: language)
                var candidate = MovieCandidate(id: details.id, title: details.title, originalTitle: details.originalTitle,
                                               year: details.year, runtime: details.runtime, score: 1)
                movie.confidence = 1
                if let runtime = details.runtime, runtime > 0, let seconds = movie.info?.duration,
                   movie.parsed.edition == nil, abs(seconds / 60 - Double(runtime)) > 30 {
                    movie.notes.append("Runtime is \(Int(seconds / 60)) min, TMDB says \(runtime) min")
                    movie.confidence = 0.6
                    candidate.score = 0.6
                }
                movie.candidates = [candidate]
                movie.selectedID = candidate.id
                return movie
            } catch let error as TMDBError where error == .invalidKey || error == .missingKey {
                throw error
            } catch {
                movie.notes.append("TMDB ID \(id) not found: \(error.localizedDescription)")
            }
        }

        let query = Edition.strip(movie.parsed.title).nilIfBlank ?? movie.parsed.title
        guard !query.isEmpty else {
            movie.notes.append("No title in the name")
            return movie
        }
        do {
            let candidates = try await MovieMatcher.match(query: query, year: movie.parsed.year,
                                                          durationSeconds: movie.info?.duration,
                                                          language: language, database: database)
            movie.candidates = candidates
            movie.selectedID = candidates.first?.id
            movie.confidence = MovieMatcher.confidence(candidates)
            if candidates.isEmpty { movie.notes.append("No TMDB match for \"\(query)\"") }
        } catch let error as TMDBError where error == .invalidKey || error == .missingKey {
            throw error
        } catch {
            movie.notes.append(error.localizedDescription)
        }
        return movie
    }

    /// The user picked a movie (from the list or by TMDB ID): it counts as sure.
    public static func choose(_ candidate: MovieCandidate, for movie: LibraryMovie) -> LibraryMovie {
        var movie = movie
        var candidate = candidate
        candidate.score = 1
        movie.candidates.removeAll { $0.id == candidate.id }
        movie.candidates.insert(candidate, at: 0)
        movie.selectedID = candidate.id
        movie.confidence = 1
        movie.skipped = false
        movie.include = true
        return movie
    }

    // MARK: - Planning

    /// True if a group tag is the user's own (or the default "boe"): it is replaced by the tag from Settings.
    static func isOwnTag(_ group: String, builder: SceneNameBuilder) -> Bool {
        let lower = group.lowercased()
        return lower == SceneNameBuilder.defaultTag || lower == builder.tag.lowercased()
    }

    /// Sets the release group tag of the builder for one row. Automatic (nil): someone else's
    /// release keeps its group tag, own rips and untagged files get the tag from Settings.
    public static func applyTag(_ choice: ReleaseTagChoice?, group: String?, to builder: inout SceneNameBuilder) {
        guard let choice else {
            if let group, !isOwnTag(group, builder: builder) {
                builder.tag = group
                builder.options.releaseTag = true
            }
            return
        }
        switch choice {
        case .mine:
            builder.options.releaseTag = true
        case .keepOriginal:
            builder.tag = group ?? ""
            builder.options.releaseTag = group != nil
        case .noTag:
            builder.options.releaseTag = false
        case .custom(let tag):
            builder.tag = tag
            builder.options.releaseTag = true
        }
    }

    /// The scene name for one movie, and notes on what was assumed.
    public static func name(for movie: LibraryMovie, candidate: MovieCandidate, info: MediaInfo,
                            builder: SceneNameBuilder) -> (name: String, assumptions: [String]) {
        var quality = Quality(info)
        var assumptions: [String] = []
        let remux = movie.effectiveRemux(builder)
        if let source = movie.effectiveSource {
            quality.source = source
        } else {
            // Nothing in the old name: own rips are disc remuxes, the resolution tells DVD from Blu-ray.
            assumptions.append("Source not in the old name: assumed \(quality.source)" + (remux ? " REMUX" : ""))
        }
        var builder = builder
        if !remux { builder.remuxToken = "" }
        applyTag(movie.tagOverride, group: movie.parsed.group, to: &builder)
        let name = builder.movieName(title: candidate.title, year: candidate.year,
                                     edition: movie.effectiveEdition, quality: quality)
        return (name, assumptions)
    }

    /// Works out new names, operations and status for every movie, then blocks the rows whose target
    /// already exists or would collide with another row. Rows never block each other's renames.
    public static func plan(_ movies: [LibraryMovie], builder: SceneNameBuilder,
                            fileManager: FileManager = .default) -> [LibraryMovie] {
        var result = movies.map { planOne($0, builder: builder, fileManager: fileManager) }

        // Collisions between rows: same target, or a target that is another row's current name.
        var targets: [String: [Int]] = [:]
        var sources: [String: Int] = [:]
        for (index, movie) in result.enumerated() where !movie.operations.isEmpty {
            for op in movie.operations {
                targets[key(op.destination), default: []].append(index)
                sources[key(op.source)] = index
            }
        }
        for (index, movie) in result.enumerated() where !movie.operations.isEmpty {
            var problems: [String] = []
            for op in movie.operations {
                let target = key(op.destination)
                if (targets[target] ?? []).count > 1 {
                    problems.append("Another file would get the same name: \(op.destination.lastPathComponent)")
                } else if let other = sources[target], other != index {
                    problems.append("Would take the current name of another movie: \(op.destination.lastPathComponent)")
                } else if Renamer.isDirectory(op.source, fileManager: fileManager),
                          Renamer.crossesVolumes(op, fileManager: fileManager) {
                    problems.append("Folder would leave its volume: \(op.source.lastPathComponent)")
                } else if fileManager.fileExists(atPath: op.destination.path),
                          !Renamer.isCaseOnlyRename(from: op.source, to: op.destination) {
                    problems.append("Already exists, not overwritten: \(op.destination.lastPathComponent)")
                }
            }
            if !problems.isEmpty {
                result[index].status = .conflict
                result[index].problems += problems
            }
        }
        return result
    }

    /// Plans one movie without looking at the others (no collision check); `plan` does the full pass.
    public static func planOne(_ movie: LibraryMovie, builder: SceneNameBuilder,
                               fileManager: FileManager = .default) -> LibraryMovie {
        var movie = movie
        movie.newFileName = nil
        movie.newFolderName = nil
        movie.operations = []
        movie.problems = movie.notes
        if movie.skipped {
            movie.status = .skipped
            return movie
        }
        if movie.multipleVideos {
            movie.status = .check
            movie.problems.append("Several main videos in this folder: rename them by hand")
            return movie
        }
        guard let candidate = movie.selected else {
            movie.status = .check
            if movie.notes.isEmpty { movie.problems.append("Not recognized") }
            return movie
        }
        guard let info = movie.info else {
            movie.status = .check
            if movie.notes.isEmpty { movie.problems.append("The file could not be read") }
            return movie
        }

        let (name, assumptions) = Self.name(for: movie, candidate: candidate, info: info, builder: builder)
        movie.problems += assumptions
        movie.newFileName = name + (movie.video.pathExtension.isEmpty ? "" : "." + movie.video.pathExtension)
        let parent = movie.folder ?? movie.video.deletingLastPathComponent()
        // Files are renamed inside their current folder first; the folder follows as the last step.
        var operations = FilePlanner.operations(for: movie.video, name: name, in: parent, fileManager: fileManager)
            .filter { !samePath($0.source, $0.destination) }
        if let folder = movie.folder, !isVolumeRoot(folder) {
            let folderName = builder.movieFolder(name: name, tmdbID: candidate.id)
            movie.newFolderName = folderName
            if folder.lastPathComponent.precomposedStringWithCanonicalMapping != folderName.precomposedStringWithCanonicalMapping {
                operations.append(RenameOperation(
                    source: folder,
                    destination: folder.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)))
            }
        }
        movie.operations = operations
        if operations.isEmpty {
            movie.status = .unchanged
        } else if !assumptions.isEmpty || movie.confidence < Classifier.askThreshold || !movie.notes.isEmpty {
            movie.status = .check
            if movie.confidence < Classifier.askThreshold {
                movie.problems.append("Unsure match (\(Int((movie.confidence * 100).rounded())) %)")
            }
        } else {
            movie.status = .rename
        }
        return movie
    }

    /// All operations of the rows that will be renamed, files of a movie before its folder.
    public static func operations(_ movies: [LibraryMovie]) -> [RenameOperation] {
        movies.filter(\.willRename).flatMap(\.operations)
    }

    // MARK: - Report

    /// Text of the preview for the chat: every row with old and new name and its status.
    public static func report(_ movies: [LibraryMovie], root: URL?) -> String {
        var lines = ["RipRenamer – Rename Library preview"]
        if let root { lines.append("Folder: \(root.path)") }
        let counts = [LibraryMovie.Status.rename, .check, .conflict, .unchanged, .skipped].map { status in
            "\(movies.filter { $0.status == status }.count) \(status.rawValue)"
        }
        lines.append("Movies: \(movies.count) (" + counts.joined(separator: ", ") + ")")
        for movie in movies {
            lines.append("")
            let mark = movie.willRename ? "[x]" : "[ ]"
            let relative = root.map { relativePath(movie.video, to: $0) } ?? movie.video.lastPathComponent
            lines.append("\(mark) \(movie.status.rawValue.uppercased()): \(relative)")
            if let new = movie.newFileName, new != movie.video.lastPathComponent {
                lines.append("    file   → \(new)")
            }
            if let op = movie.folderOperation {
                lines.append("    folder: \(op.source.lastPathComponent) → \(op.destination.lastPathComponent)")
            }
            if let candidate = movie.selected {
                lines.append("    TMDB \(candidate.id): \(candidate.title)" + (candidate.year.map { " (\($0))" } ?? "")
                             + " – \(Int((movie.confidence * 100).rounded())) %")
            }
            if let info = movie.info {
                let q = Quality(info)
                lines.append("    probe: \([q.resolution, q.video, q.audio, q.language].compactMap { $0 }.joined(separator: " · "))"
                             + ", \(Int(info.duration / 60)) min")
            }
            let p = movie.parsed
            lines.append("    parsed: \"\(p.title)\"" + (p.year.map { " \($0)" } ?? "")
                         + (p.edition.map { ", edition \($0)" } ?? "") + (p.source.map { ", \($0)" } ?? "")
                         + (p.remux ? ", REMUX" : "") + (p.group.map { ", group \($0)" } ?? "")
                         + (p.tmdbID.map { ", tmdbid \($0)" } ?? ""))
            let manual = [movie.sourceOverride.map { $0.isEmpty ? "no source" : "source \($0)" },
                          movie.remuxOverride.map { $0 ? "REMUX" : "no REMUX" },
                          movie.editionOverride.map { $0.isEmpty ? "no edition" : "edition \($0)" },
                          movie.tagOverride.map { "tag: \($0.label)" }].compactMap { $0 }
            if !manual.isEmpty { lines.append("    set by hand: " + manual.joined(separator: ", ")) }
            for problem in movie.problems { lines.append("    note: \(problem)") }
        }
        return lines.joined(separator: "\n")
    }

    public static func relativePath(_ url: URL, to root: URL) -> String {
        let base = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return url.lastPathComponent }
        return String(path.dropFirst(base.count + 1))
    }
}

/// The release group tag the user chose for a row in the library window.
public enum ReleaseTagChoice: Hashable, Sendable {
    /// The tag from Settings.
    case mine
    /// The group tag of the old name, none if it had none.
    case keepOriginal
    /// No tag at all.
    case noTag
    /// A tag typed by the user, already checked with SceneNameBuilder.validTag.
    case custom(String)

    public var label: String {
        switch self {
        case .mine: return "my tag"
        case .keepOriginal: return "original"
        case .noTag: return "none"
        case .custom(let tag): return tag
        }
    }
}

/// A library row with a checkmark.
public protocol CheckableRow {
    var id: URL { get }
    var status: LibraryMovie.Status { get }
    var include: Bool? { get set }
}

extension LibraryMovie: CheckableRow {}
extension LibraryEntry: CheckableRow {}

extension CheckableRow {
    /// Rows the user can check: renames and rows that need a look.
    public var canCheck: Bool { status == .rename || status == .check }
}

public enum RowChecking {
    /// Checks or unchecks every checkable row in `visible`, skipping rows still being looked up.
    public static func setAll<Row: CheckableRow>(_ value: Bool, in rows: inout [Row], visible: Set<URL>, pending: Set<URL> = []) {
        for index in rows.indices where visible.contains(rows[index].id) && rows[index].canCheck && !pending.contains(rows[index].id) {
            rows[index].include = value
        }
    }

    /// State of the "check all" box: true when every checkable row in `visible` is checked, false when none is
    /// (or there is none), nil when some are.
    public static func state<Row: CheckableRow>(of rows: [Row], visible: Set<URL>, pending: Set<URL> = []) -> Bool? {
        let checks = rows.filter { visible.contains($0.id) && $0.canCheck && !pending.contains($0.id) }
            .map { $0.include ?? ($0.status == .rename) }
        return combined(checks)
    }

    /// true when all are true, false when none is (or the list is empty), nil when mixed.
    public static func combined(_ checks: [Bool]) -> Bool? {
        if checks.isEmpty || checks.allSatisfy({ !$0 }) { return false }
        return checks.allSatisfy { $0 } ? true : nil
    }
}

/// Columns the Rename Library tables can be sorted by.
public enum LibrarySortColumn: String, Codable, Sendable, CaseIterable {
    case status, current, new, confidence, notes

    /// Rows that need a look first.
    public static func rank(_ status: LibraryMovie.Status) -> Double {
        switch status {
        case .check: return 0
        case .conflict: return 1
        case .rename: return 2
        case .unchanged: return 3
        case .skipped: return 4
        }
    }

    public func key(_ movie: LibraryMovie) -> [SortValue] {
        switch self {
        case .status: return [.number(Self.rank(movie.status))]
        case .current: return [.text(movie.video.lastPathComponent)]
        case .new: return [.text(movie.newFileName)]
        case .confidence: return [.number(movie.selected == nil ? nil : movie.confidence)]
        case .notes: return [.text(movie.problems.joined(separator: "; "))]
        }
    }

    public func key(_ entry: LibraryEntry) -> [SortValue] {
        switch self {
        case .status: return [.number(Self.rank(entry.status))]
        case .current: return [.text(entry.url.lastPathComponent)]
        case .new: return [.text(entry.newName)]
        case .confidence: return [.number(entry.kind != .season && entry.confidence > 0 ? entry.confidence : nil)]
        case .notes: return [.text(entry.problems.joined(separator: "; "))]
        }
    }
}
