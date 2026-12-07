import Foundation
import Observation
import RipRenamerCore

/// The user's choices for one movie file.
struct MovieProposal: Equatable {
    var candidates: [MovieCandidate] = []
    var selectedID: Int?
    var edition: String = ""
    var include = false
    var error: String?

    var selected: MovieCandidate? { candidates.first { $0.id == selectedID } }
}

/// One series season found in the folder: its TheTVDB match and episode list.
struct SeriesGroup: Equatable {
    var key: String
    var query: String
    var season: Int
    var year: Int?
    var language: String
    var candidates: [SeriesCandidate] = []
    var selectedID: Int?
    /// 1 when the user picked or confirmed the series earlier.
    var seriesConfidence: Double = 0
    var episodes: [EpisodeInfo] = []
    /// Evidence per file path from the frames and from the credits read in the video.
    var images: [String: ImageEvidence.FileEvidence] = [:]
    var credits: [String: ImageEvidence.FileEvidence] = [:]
    /// Credit names found per file path, shown in the details.
    var creditNames: [String: [String]] = [:]
    var tmdb: TMDBSeries?
    var error: String?
    /// Series that already have a folder in the library, shown first in the choice sheet.
    var inLibrary: Set<Int> = []

    var selected: SeriesCandidate? { candidates.first { $0.id == selectedID } }
    /// Credits and frames together, per file path.
    var evidence: [String: ImageEvidence.FileEvidence] {
        var result: [String: ImageEvidence.FileEvidence] = [:]
        for key in Set(images.keys).union(credits.keys) {
            result[key] = ImageEvidence.FileEvidence.combine(images[key], credits[key])
        }
        return result
    }
    /// Episodes offered in the picker: this season plus specials.
    var pickable: [EpisodeInfo] {
        episodes.filter { $0.season == season || $0.season == 0 }
            .sorted { ($0.season == 0 ? 1 : 0, $0.season, $0.number) < ($1.season == 0 ? 1 : 0, $1.season, $1.number) }
    }
}

/// How long one step took, for the report.
struct TimingEntry: Equatable {
    var label: String
    var seconds: Double
    var detail: String = ""
}

/// The user's choices for one episode file.
struct EpisodeProposal: Equatable {
    var groupKey: String
    var episodeID: Int?
    var include = false
    var confidence: Double = 0
    var notes: [String] = []
    var chosenByHand = false
    /// The file fits no episode: probably a bonus feature ripped by mistake.
    var likelyExtra = false
    /// Best candidates with their partial scores (shown in the report).
    var ranking: [String] = []
}

@MainActor
@Observable
final class ScanModel {
    var items: [ScanItem] = []
    var kindOverrides: [URL: MediaKind] = [:]
    var proposals: [URL: MovieProposal] = [:]
    var seriesGroups: [String: SeriesGroup] = [:]
    var episodeProposals: [URL: EpisodeProposal] = [:]
    var isScanning = false
    var isMatching = false
    var progress: (done: Int, total: Int) = (0, 0)
    var errorMessage: String?
    var infoMessage: String?
    var statusText: String?
    /// Durations of the last scan and match run, listed in the report.
    var timings: [TimingEntry] = []

    func lap(_ label: String, since start: ContinuousClock.Instant, detail: String = "") {
        let elapsed = ContinuousClock.now - start
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        timings.append(TimingEntry(label: label, seconds: seconds, detail: detail))
    }
    /// Groups waiting for the user to pick the series, shown one after another as a sheet.
    var pendingSeriesChoices: [String] = []
    /// Per file and episode: the frame of the file closest to TheTVDB's still, for checking by eye.
    var bestFrames: [URL: [Int: FrameMatch]] = [:]
    let stillCache = StillCache()
    var lastScannedFolder: String?
    var canUndo = false

    let renamer = Renamer(journalFolder: Renamer.defaultJournalFolder())
    let nameBuilder = SceneNameBuilder()

    init() {
        canUndo = renamer.lastUndoable() != nil
    }

    // MARK: - Scan

    func scan(settings: AppSettings, folder: String? = nil) async {
        guard !isScanning else { return }
        let path = folder ?? lastScannedFolder ?? settings.inboxFolder
        errorMessage = nil

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            errorMessage = "Folder not found: \(path). Is the volume mounted?"
            return
        }
        guard let probe = FFProbe.locate(override: settings.ffprobePath) else {
            errorMessage = FFProbeError.toolNotFound.localizedDescription
            return
        }

        isScanning = true
        progress = (0, 0)
        defer { isScanning = false }
        timings = []
        let scanStart = ContinuousClock.now

        let result = await Scanner.scan(folder: URL(fileURLWithPath: path), probe: probe) { done, total in
            Task { @MainActor in self.progress = (done, total) }
        }
        items = result
        let present = Set(result.map(\.url))
        proposals = proposals.filter { present.contains($0.key) }
        episodeProposals = episodeProposals.filter { present.contains($0.key) }
        kindOverrides = kindOverrides.filter { present.contains($0.key) }
        lastScannedFolder = path
        lap("Scan (ffprobe)", since: scanStart, detail: "\(result.count) files")
        if result.isEmpty { errorMessage = "No MKV files in \(path)." }
    }

    // MARK: - Types

    func kind(of item: ScanItem) -> MediaKind? {
        kindOverrides[item.url] ?? item.classification?.kind
    }

    func setKind(_ kind: MediaKind?, for urls: Set<URL>) {
        for url in urls {
            kindOverrides[url] = kind
            if kind != .movie { proposals[url] = nil }
            if kind != .episode { episodeProposals[url] = nil }
        }
    }

    var movieItems: [ScanItem] { items.filter { kind(of: $0) == .movie } }
    var episodeItems: [ScanItem] { items.filter { kind(of: $0) == .episode } }
    var hasMatchableItems: Bool { !movieItems.isEmpty || !episodeItems.isEmpty }

    // MARK: - Match

    func matchAll(settings: AppSettings) async {
        guard !isMatching else { return }
        errorMessage = nil
        isMatching = true
        defer { isMatching = false }
        progress = (0, movieItems.count + episodeItems.count)
        timings.removeAll { $0.label != "Scan (ffprobe)" }
        let matchStart = ContinuousClock.now
        if !movieItems.isEmpty {
            let start = ContinuousClock.now
            await matchMovies(settings: settings)
            lap("Movie lookup (TMDB)", since: start, detail: "\(movieItems.count) files")
        }
        if !episodeItems.isEmpty { await matchEpisodes(settings: settings) }
        lap("Match total", since: matchStart)
    }

    private func matchMovies(settings: AppSettings) async {
        guard !settings.tmdbKey.isEmpty else {
            errorMessage = TMDBError.missingKey.localizedDescription
            return
        }
        let database = TMDBClient(key: settings.tmdbKey)
        for item in movieItems {
            var proposal = proposals[item.url] ?? MovieProposal()
            if proposal.edition.isEmpty {
                proposal.edition = Edition.detect(in: [item.info?.containerTitle, item.url.lastPathComponent]
                    .compactMap { $0 }.joined(separator: " ")) ?? ""
            }
            do {
                let candidates = try await MovieMatcher.match(
                    query: MovieMatcher.query(for: item.label, fileName: item.url.lastPathComponent),
                    year: item.label.year,
                    durationSeconds: item.info?.duration,
                    language: MovieMatcher.language(for: item.quality),
                    database: database)
                proposal.candidates = candidates
                proposal.selectedID = candidates.first?.id
                proposal.include = MovieMatcher.confidence(candidates) >= Classifier.askThreshold
                proposal.error = candidates.isEmpty ? "No TMDB match for \"\(item.label.title)\"" : nil
            } catch {
                proposal.error = error.localizedDescription
                if (error as? TMDBError) == .invalidKey {
                    proposals[item.url] = proposal
                    errorMessage = error.localizedDescription
                    return
                }
            }
            proposals[item.url] = proposal
            progress = (progress.done + 1, progress.total)
        }
    }

    static func groupKey(for item: ScanItem) -> String {
        Edition.strip(item.label.title).lowercased() + "#" + String(item.label.season ?? 1)
    }

    private func matchEpisodes(settings: AppSettings) async {
        guard !settings.tvdbKey.isEmpty else {
            errorMessage = TVDBError.missingKey.localizedDescription
            return
        }
        let database = TVDBClient(apiKey: settings.tvdbKey)
        let library = LibraryIndex.load(roots: settings.seriesFolders.map { URL(fileURLWithPath: $0) })
        let groups = Dictionary(grouping: episodeItems, by: ScanModel.groupKey(for:))
        for (key, members) in groups.sorted(by: { $0.key < $1.key }) {
            let first = members[0]
            let query = Edition.strip(first.label.title)
            var group = SeriesGroup(key: key, query: query, season: first.label.season ?? 1,
                                    year: first.label.year,
                                    language: SeriesMatcher.language(for: first.quality))
            do {
                let searchStart = ContinuousClock.now
                group.candidates = try await SeriesMatcher.match(query: query, year: group.year, database: database)
                lap("Series search (TheTVDB)", since: searchStart, detail: "\"\(query)\" S\(group.season)")
                group.inLibrary = Set(group.candidates.filter { library.isInLibrary($0, query: query) }.map(\.id))
                if let remembered = settings.seriesChoices[query.lowercased()],
                   group.candidates.contains(where: { $0.id == remembered }) {
                    group.selectedID = remembered
                    group.seriesConfidence = 1
                } else if let preferred = library.preferredCandidate(for: query, among: group.candidates) {
                    group.selectedID = preferred.id
                    group.seriesConfidence = 0.95
                } else {
                    group.selectedID = group.candidates.first?.id
                    group.seriesConfidence = SeriesMatcher.confidence(group.candidates)
                    if group.candidates.count > 1, group.seriesConfidence < Classifier.askThreshold {
                        // Several series fit equally: ask instead of guessing.
                        group.selectedID = nil
                        pendingSeriesChoices.append(key)
                    }
                }
                if group.candidates.isEmpty { group.error = "No TheTVDB match for \"\(query)\"" }
                seriesGroups[key] = group
                if group.selectedID != nil {
                    await loadEpisodes(groupKey: key, settings: settings, database: database)
                } else {
                    assignEpisodes(groupKey: key)
                }
            } catch {
                group.error = error.localizedDescription
                seriesGroups[key] = group
                if (error as? TVDBError) == .invalidKey {
                    errorMessage = error.localizedDescription
                    return
                }
            }
            progress = (progress.done + members.count, progress.total)
        }
    }

    /// The user picked another series for a group: remember it and number the files again.
    func selectSeries(_ id: Int, groupKey: String, settings: AppSettings) async {
        guard var group = seriesGroups[groupKey] else { return }
        pendingSeriesChoices.removeAll { $0 == groupKey }
        group.selectedID = id
        group.seriesConfidence = 1
        group.images = [:]
        group.credits = [:]
        group.creditNames = [:]
        seriesGroups[groupKey] = group
        settings.seriesChoices[group.query.lowercased()] = id
        await loadEpisodes(groupKey: groupKey, settings: settings, database: TVDBClient(apiKey: settings.tvdbKey))
    }

    private func loadEpisodes(groupKey: String, settings: AppSettings, database: SeriesDatabase) async {
        guard var group = seriesGroups[groupKey], let series = group.selected else { return }
        let detail = "\(group.query) S\(group.season)"
        do {
            let episodesStart = ContinuousClock.now
            group.episodes = try await database.episodes(seriesID: series.id, order: settings.episodeOrder,
                                                         language: group.language)
            lap("Episode list (TheTVDB)", since: episodesStart, detail: "\(detail), \(group.episodes.count) episodes")
            group.error = nil
            // TMDB's runtimes are closer to the real files; numbering only matches in aired order.
            if !settings.tmdbKey.isEmpty, settings.episodeOrder == .aired {
                statusText = "Loading episode details from TMDB…"
                let tmdbStart = ContinuousClock.now
                defer { lap("Episode details (TMDB)", since: tmdbStart, detail: detail) }
                group.tmdb = try? await TMDBClient(key: settings.tmdbKey)
                    .series(tvdbID: series.id, seasons: [group.season, 0])
                if let tmdb = group.tmdb { group.episodes = tmdb.applyRuntimes(to: group.episodes) }
                statusText = nil
            }
        } catch {
            group.episodes = []
            group.error = error.localizedDescription
        }
        seriesGroups[groupKey] = group
        assignEpisodes(groupKey: groupKey)
        if settings.compareStills, !group.episodes.isEmpty {
            let start = ContinuousClock.now
            await compareStills(groupKey: groupKey, settings: settings)
            lap("Credits and frames", since: start, detail: detail)
        }
    }

    /// Looks inside the files: reads the credits and compares frames with the episode stills
    /// of TheTVDB and TMDB. Credits come first; frames are only compared where the credits weren't clear.
    private func compareStills(groupKey: String, settings: AppSettings) async {
        guard let group = seriesGroups[groupKey],
              let ffmpeg = FrameExtractor.locate(nextTo: FFProbe.locate(override: settings.ffprobePath)) else { return }
        let extractor = FrameExtractor(ffmpeg: ffmpeg)
        let members = episodeItems.filter { ScanModel.groupKey(for: $0) == groupKey }
        let candidates = EpisodeAssigner.candidates(season: group.season, episodes: group.episodes,
                                                    durations: members.map { $0.info?.duration ?? 0 })
        defer { statusText = nil }

        #if canImport(Vision)
        // 1. Credits: "Written by …", "Directed by …" and the cast, matched with TMDB.
        let credits = group.tmdb?.credits(for: candidates) ?? [:]
        var decided = Set<URL>()
        if !credits.isEmpty {
            for (index, item) in members.enumerated() {
                statusText = "Reading credits of file \(index + 1) of \(members.count)…"
                // The opening usually settles it; the end credits (cast) are only read when it doesn't.
                let duration = item.info?.duration ?? 0
                let name = item.url.lastPathComponent
                var lines: [String] = []
                for (part, isEnd) in [("opening", false), ("end credits", true)] {
                    if isEnd, let evidence = CreditMatcher.evidence(CreditMatcher.scores(text: lines, credits: credits)),
                       evidence.strength >= 0.6 { break }
                    let extractStart = ContinuousClock.now
                    let frames = isEnd ? await extractor.endCreditFrames(for: item.url, duration: duration)
                                       : await extractor.openingCreditFrames(for: item.url, duration: duration)
                    lap("Credits: extract frames", since: extractStart, detail: "\(name), \(part), \(frames.count) frames")
                    let ocrStart = ContinuousClock.now
                    let found = await CreditReader.lines(in: frames)
                    lap("Credits: text recognition", since: ocrStart, detail: "\(name), \(part), \(found.count) lines")
                    lines += found
                }
                let scores = CreditMatcher.scores(text: lines, credits: credits)
                let evidence = CreditMatcher.evidence(scores)
                seriesGroups[groupKey]?.credits[item.url.path] = evidence
                seriesGroups[groupKey]?.creditNames[item.url.path] = CreditMatcher.foundNames(text: lines, credits: credits)
                if (evidence?.strength ?? 0) >= 0.6 { decided.insert(item.url) }
                assignEpisodes(groupKey: groupKey)
            }
        }

        // 2. Frames against stills, for the files the credits didn't settle.
        let open = members.filter { !decided.contains($0.url) }
        guard !open.isEmpty else { return }
        var stills: [Int: [URL]] = [:]
        let stillsStart = ContinuousClock.now
        for (index, episode) in candidates.enumerated() {
            statusText = "Loading episode stills \(index + 1) of \(candidates.count)…"
            if let url = await stillCache.still(for: episode) { stills[episode.id, default: []].append(url) }
            if !settings.tmdbKey.isEmpty, let tvID = group.tmdb?.tvID, let tmdb = group.tmdb?.episode(for: episode),
               let remotes = try? await TMDBClient(key: settings.tmdbKey).stills(tvID: tvID, season: tmdb.season, number: tmdb.number) {
                for (offset, remote) in remotes.enumerated() {
                    if let url = await stillCache.image(remote, name: "tmdb-\(tvID)-\(tmdb.season)-\(tmdb.number)-\(offset)") {
                        stills[episode.id, default: []].append(url)
                    }
                }
            }
        }
        lap("Episode stills download", since: stillsStart, detail: "\(candidates.count) episodes, \(stills.values.map(\.count).reduce(0, +)) images")
        guard !stills.isEmpty else { return }
        var distances: [String: [Int: Double]] = [:]
        for (index, item) in open.enumerated() {
            statusText = "Reading key frames of file \(index + 1) of \(open.count)…"
            let extractStart = ContinuousClock.now
            let keyframes = await extractor.keyframes(for: item.url, duration: item.info?.duration ?? 0)
            lap("Key frames: extract", since: extractStart, detail: "\(item.url.lastPathComponent), \(keyframes.count) frames")
            statusText = "Comparing file \(index + 1) of \(open.count) with episode stills…"
            let compareStart = ContinuousClock.now
            let matches = await VisualMatcher.bestMatches(frames: keyframes, stills: stills)
            lap("Key frames: compare", since: compareStart, detail: item.url.lastPathComponent)
            bestFrames[item.url] = matches
            distances[item.url.path] = matches.mapValues(\.distance)
        }
        seriesGroups[groupKey]?.images = ImageEvidence.evaluate(distances)
        #endif
        assignEpisodes(groupKey: groupKey)
    }

    private func assignEpisodes(groupKey: String) {
        guard let group = seriesGroups[groupKey] else { return }
        let members = episodeItems.filter { ScanModel.groupKey(for: $0) == groupKey }
        let files = members.map {
            EpisodeFile(id: $0.url.path, disc: $0.label.disc, titleIndex: $0.label.titleIndex,
                        duration: $0.info?.duration ?? 0)
        }
        let result = EpisodeAssigner.assign(files: files, season: group.season, episodes: group.episodes,
                                            images: group.evidence)
        for item in members {
            let assignment = result[item.url.path]
            let confidence = min(assignment?.confidence ?? 0, group.seriesConfidence)
            var notes = assignment?.notes ?? []
            if group.selected == nil, !group.candidates.isEmpty {
                notes = ["Several series are called \"\(group.query)\": pick one"]
            } else if group.seriesConfidence < Classifier.askThreshold, group.selected != nil {
                notes.insert("Several series fit \"\(group.query)\": check the series", at: 0)
            }
            episodeProposals[item.url] = EpisodeProposal(
                groupKey: groupKey, episodeID: assignment?.episode?.id,
                include: assignment?.episode != nil && confidence >= Classifier.askThreshold,
                confidence: confidence, notes: notes, likelyExtra: assignment?.likelyExtra ?? false,
                ranking: assignment?.ranking ?? [])
        }
    }

    func selectEpisode(_ id: Int?, for item: ScanItem) {
        guard var proposal = episodeProposals[item.url] else { return }
        proposal.episodeID = id
        proposal.chosenByHand = true
        proposal.include = id != nil
        episodeProposals[item.url] = proposal
    }

    func confidence(for item: ScanItem) -> Double? {
        if let proposal = episodeProposals[item.url] {
            return proposal.chosenByHand ? 1 : proposal.confidence
        }
        guard let proposal = proposals[item.url], !proposal.candidates.isEmpty else { return nil }
        guard proposal.selectedID == proposal.candidates.first?.id else { return 1 }
        return MovieMatcher.confidence(proposal.candidates)
    }

    func isIncluded(_ item: ScanItem) -> Bool {
        episodeProposals[item.url]?.include ?? proposals[item.url]?.include ?? false
    }

    func setIncluded(_ include: Bool, for item: ScanItem) {
        if episodeProposals[item.url] != nil {
            episodeProposals[item.url]?.include = include
        } else {
            proposals[item.url]?.include = include
        }
    }

    func matchError(for item: ScanItem) -> String? {
        if let proposal = episodeProposals[item.url] {
            return seriesGroups[proposal.groupKey]?.error ?? (proposal.episodeID == nil ? proposal.notes.first : nil)
        }
        return proposals[item.url]?.error
    }

    func hasProposal(_ item: ScanItem) -> Bool {
        episodeProposals[item.url] != nil || proposals[item.url] != nil
    }

    // MARK: - Names

    func episode(for item: ScanItem) -> EpisodeInfo? {
        guard let proposal = episodeProposals[item.url], let id = proposal.episodeID,
              let group = seriesGroups[proposal.groupKey] else { return nil }
        return group.episodes.first { $0.id == id }
    }

    func newName(for item: ScanItem) -> String? {
        guard let quality = item.quality else { return nil }
        if let proposal = episodeProposals[item.url] {
            guard let group = seriesGroups[proposal.groupKey], let series = group.selected,
                  let episode = episode(for: item) else { return nil }
            return nameBuilder.episodeName(series: series.name, year: series.year, season: episode.season,
                                           episode: episode.number, title: episode.name, quality: quality)
        }
        guard let proposal = proposals[item.url], let movie = proposal.selected else { return nil }
        return nameBuilder.movieName(title: movie.title, year: movie.year,
                                     edition: proposal.edition, quality: quality)
    }

    func operations(for item: ScanItem) -> [RenameOperation] {
        guard let name = newName(for: item) else { return [] }
        if episodeProposals[item.url] != nil {
            // Episodes are renamed where they are; sorting into series folders follows in phase 4.
            return FilePlanner.operations(for: item.url, name: name, in: item.url.deletingLastPathComponent())
        }
        guard let movie = proposals[item.url]?.selected else { return [] }
        // Movies get their own folder in the scanned folder; moving into the library follows in phase 4.
        let root = URL(fileURLWithPath: lastScannedFolder ?? item.url.deletingLastPathComponent().path)
        return MoviePlanner.operations(for: item.url, name: name,
                                       folderName: nameBuilder.movieFolder(name: name, tmdbID: movie.id),
                                       targetRoot: root)
    }

    var plannedOperations: [RenameOperation] {
        items.filter(isIncluded).flatMap(operations(for:))
    }

    var problems: [RenameProblem] { Renamer.validate(plannedOperations) }

    // MARK: - Apply / Undo

    func apply(settings: AppSettings) async {
        let operations = plannedOperations
        guard !operations.isEmpty else { return }
        do {
            let journal = try renamer.apply(operations)
            infoMessage = "Renamed \(journal.done.count) files. Undo is available."
        } catch {
            errorMessage = error.localizedDescription
        }
        canUndo = renamer.lastUndoable() != nil
        await scan(settings: settings)
    }

    func undoLast(settings: AppSettings) async {
        guard let journal = renamer.lastUndoable() else { return }
        do {
            try renamer.undo(journal)
            infoMessage = "Restored \(journal.done.count) files to their old names."
        } catch {
            errorMessage = error.localizedDescription
        }
        canUndo = renamer.lastUndoable() != nil
        await scan(settings: settings)
    }
}
