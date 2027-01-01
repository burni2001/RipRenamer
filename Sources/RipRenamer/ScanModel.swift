import Foundation
import AppKit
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
    /// The disc name gave no season; it was picked by the length of the files.
    var seasonFromLength = false
    var year: Int?
    /// Language of the episode titles: the one chosen for the series, else `audioLanguage`.
    var language: String
    /// Title language that fits the audio of the group's first file.
    var audioLanguage: String = ""
    var candidates: [SeriesCandidate] = []
    var selectedID: Int?
    /// 1 when the user picked or confirmed the series earlier.
    var seriesConfidence: Double = 0
    var episodes: [EpisodeInfo] = []
    /// The aired numbering (always loaded: TMDB data is keyed by it) and, while the order is being worked out,
    /// the DVD numbering.
    var aired: [EpisodeInfo] = []
    var altEpisodes: [EpisodeInfo] = []
    var order: EpisodeOrder = .aired
    var orderNote: String?
    /// Aired and DVD numbering differ for this season and the library didn't show which one it uses.
    var orderUnsettled = false
    /// Episodes of this season already in the library folder of the series: number → file name.
    var knownEpisodes: [Int: String] = [:]
    /// The DVD numbering that was left unused when the order stayed unsettled, to show what a file would be called in it.
    var unsettledAlt: [EpisodeInfo] = []

    /// The code the episode has in the unused DVD order when that differs from its aired code, else nil.
    func unsettledNumbering(of episode: EpisodeInfo) -> String? {
        OrderDetector.differingCode(of: episode, in: unsettledAlt)
    }
    /// Evidence per file path from the frames and from the credits read in the video.
    var images: [String: ImageEvidence.FileEvidence] = [:]
    var credits: [String: ImageEvidence.FileEvidence] = [:]
    /// Evidence per file path from an episode title found in the disc name.
    var hints: [String: ImageEvidence.FileEvidence] = [:]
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
        for key in Set(images.keys).union(credits.keys).union(hints.keys) {
            result[key] = ImageEvidence.FileEvidence.combine(
                ImageEvidence.FileEvidence.combine(images[key], credits[key]), hints[key])
        }
        return result
    }
    /// Episodes offered in the picker: this season plus specials.
    var pickable: [EpisodeInfo] {
        episodes.filter { $0.season == season || $0.season == 0 }
            .sorted { ($0.season == 0 ? 1 : 0, $0.season, $0.number) < ($1.season == 0 ? 1 : 0, $1.season, $1.number) }
    }
}

/// A file the credits and frames are read from: a file of the scan, or a named library file used to learn the order.
private struct EvidenceSubject {
    var url: URL
    var duration: TimeInterval
}

/// How long one step took, for the report.
struct TimingEntry: Equatable {
    var label: String
    var seconds: Double
    var detail: String = ""
}

/// A test run on the user's own named library files: the answer key for each file.
struct BenchmarkRun: Equatable {
    var seed: UInt64
    var truth: [URL: SampledFile]
    var seasonCount: Int
}

/// The user's choices for one episode file.
struct EpisodeProposal: Equatable {
    var groupKey: String
    var episodeID: Int?
    var include = false
    var confidence: Double = 0
    var notes: [String] = []
    var chosenByHand = false
    /// A double episode: the episode after `episodeID` that the same file holds.
    var secondEpisodeID: Int?
    /// The file fits no episode: probably a bonus feature ripped by mistake.
    var likelyExtra = false
    /// Goes into the name, e.g. "Extended" for the longer cut of an episode. Editable; a value typed by hand stays.
    var edition: String = ""
    var editionByHand = false
    /// Best candidates with their partial scores (shown in the report).
    var ranking: [String] = []
}

@MainActor
@Observable
final class ScanModel {
    var items: [ScanItem] = []
    /// Rows selected in the file list; read by the Move to Trash menu command.
    var selection = Set<URL>()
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
    /// Set while a library sample is loaded: renaming is switched off, the file names are the answer key.
    var benchmark: BenchmarkRun?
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
    /// Set while Apply or Undo copies files between volumes.
    var transferProgress: TransferProgress? {
        didSet { updateMeter() }
    }
    /// Speed and time left for the running copy.
    private(set) var transferSpeed: Double?
    private(set) var transferRemaining: TimeInterval?
    private var meter = ThroughputMeter()
    private var meterStart = Date()
    /// Set while a move or undo runs; "Cancel" in the status bar stops it.
    private(set) var cancelToken: CancelToken?

    private func updateMeter() {
        guard let progress = transferProgress else {
            meter = ThroughputMeter()
            transferSpeed = nil
            transferRemaining = nil
            return
        }
        let now = Date().timeIntervalSince(meterStart)
        meter.add(bytesDone: progress.bytesDone, at: now)
        transferSpeed = meter.bytesPerSecond
        transferRemaining = meter.remaining(bytesDone: progress.bytesDone, bytesTotal: progress.bytesTotal, at: now)
    }

    func cancelTransfer() { cancelToken?.cancel() }
    var isApplying = false
    /// Read for library placement; set by the main view.
    @ObservationIgnored var settingsRef: AppSettings?
    @ObservationIgnored private var placerCache: (key: String, placer: LibraryPlacer)?
    @ObservationIgnored private var placementCache: [URL: (name: String, placement: Placement)] = [:]

    let renamer = Renamer(journalFolder: Renamer.defaultJournalFolder())
    /// Uses the release group tag from the settings.
    var nameBuilder: SceneNameBuilder { SceneNameBuilder(tag: settingsRef?.releaseTag ?? SceneNameBuilder.defaultTag,
                                                                        options: settingsRef?.sceneOptions ?? SceneNameOptions()) }
    /// True after a scan found files and before the next Match: Match is then the next step.
    var matchPending = false
    /// Files that were matched before this run started: they keep their result and their episode (see matchAll).
    private var settledForMatch = Set<URL>()

    init() {
        canUndo = renamer.lastUndoable() != nil
    }

    // MARK: - Scan

    /// The running scan or match, so the Stop button can cancel it.
    @ObservationIgnored private var runningTask: Task<Void, Never>?

    /// True while a scan or match started with the buttons runs and can be stopped.
    private(set) var canStop = false

    func startScan(settings: AppSettings, folder: String? = nil) {
        guard runningTask == nil else { return }
        canStop = true
        runningTask = Task { await scan(settings: settings, folder: folder); runningTask = nil; canStop = false }
    }

    /// `rematchAll` throws the earlier results away and looks at every file again.
    func startMatch(settings: AppSettings, rematchAll: Bool = false) {
        guard runningTask == nil else { return }
        canStop = true
        runningTask = Task { await matchAll(settings: settings, rematchAll: rematchAll); runningTask = nil; canStop = false }
    }

    /// Stops the running scan or match. Finished results stay; running tools are terminated.
    func stop() {
        runningTask?.cancel()
        if isScanning || isMatching { statusText = "Stopping…" }
    }

    func scan(settings: AppSettings, folder: String? = nil) async {
        guard !isScanning else { return }
        invalidatePlacements()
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
        benchmark = nil
        let scanStart = ContinuousClock.now

        // The same folder again: files that did not change keep what the app knows about them (no new reading).
        let previous: [URL: ScanItem] = benchmark == nil && path == lastScannedFolder
            ? Dictionary(items.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let result = await Scanner.scan(folder: URL(fileURLWithPath: path), probe: probe, reuse: previous) { done, total in
            Task { @MainActor in self.progress = (done, total) }
        }
        if Task.isCancelled {
            // Half-read files are dropped: the list stays as it was.
            statusText = "Scan stopped"
            return
        }
        // A changed file is read again: what was found for its old version is dropped. Unchanged files keep everything.
        let unchanged = Set(result.filter { new in previous[new.url].map { $0 == new } ?? false }.map(\.url))
        items = result
        let present = Set(result.map(\.url))
        proposals = proposals.filter { present.contains($0.key) && (previous.isEmpty || unchanged.contains($0.key)) }
        episodeProposals = episodeProposals.filter { present.contains($0.key) && (previous.isEmpty || unchanged.contains($0.key)) }
        kindOverrides = kindOverrides.filter { present.contains($0.key) }
        lastScannedFolder = path
        lap("Scan (ffprobe)", since: scanStart, detail: "\(result.count) files")
        if result.isEmpty { errorMessage = "No MKV files in \(path)." }
        matchPending = hasUnmatchedItems
        if !previous.isEmpty, !unchanged.isEmpty, matchPending {
            infoMessage = "\(unchanged.count) matched files kept; Match looks only at the \(unmatchedCount) new ones."
        }
    }

    // MARK: - Benchmark

    /// Loads random seasons from the series library as if they were fresh rips: the label says only the
    /// series name and season, titles are shuffled so disc order tells nothing, and the file names are hidden
    /// from the recognition. Then Match shows how well the content-based criteria do. Nothing is renamed.
    func startBenchmark(settings: AppSettings, seasons: Int = 3, maxFiles: Int = 8, seed: UInt64? = nil) async {
        guard !isScanning else { return }
        errorMessage = nil
        guard let probe = FFProbe.locate(override: settings.ffprobePath) else {
            errorMessage = FFProbeError.toolNotFound.localizedDescription
            return
        }
        let roots = settings.seriesFolders.map { URL(fileURLWithPath: $0) }
        isScanning = true
        progress = (0, 0)
        defer { isScanning = false }
        let usedSeed = seed ?? UInt64.random(in: 1...UInt64.max)
        let sample = LibrarySampler.sample(roots: roots, seasons: seasons, maxFilesPerSeason: maxFiles, seed: usedSeed,
                                         series: settings.benchmarkSeries.trimmingCharacters(in: .whitespaces))
        guard !sample.isEmpty else {
            errorMessage = settings.benchmarkSeries.isEmpty
                ? "No named episode files (S01E02) found in the series folders. Are the volumes mounted?"
                : "No named episode files (S01E02) of \"\(settings.benchmarkSeries)\" found in the series folders. Check the spelling in Settings → Series."
            return
        }
        statusText = "Reading \(sample.count) library files…"
        let probed = await Scanner.probeFiles(sample.map(\.url), probe: probe) { done, total in
            Task { @MainActor in self.progress = (done, total) }
        }
        statusText = nil

        var truth: [URL: SampledFile] = [:]
        var random = SplitMix64(seed: usedSeed ^ 0xA5A5)
        var built: [ScanItem] = []
        for entry in sample {
            guard var item = probed.first(where: { $0.url == entry.url }) else { continue }
            truth[entry.url] = entry
            // Only what a disc label would say; no container title, no file name, no title order.
            item.label = DiscLabel(title: entry.series, year: entry.year, season: entry.season, disc: nil,
                                   titleIndex: Int(random.next() % 1000))
            item.classification = Classification(kind: .episode, confidence: 1, reasons: ["Library sample (test)"])
            built.append(item)
        }
        items = built
        proposals = [:]
        episodeProposals = [:]
        seriesGroups = [:]
        kindOverrides = [:]
        pendingSeriesChoices = []
        timings = []
        benchmark = BenchmarkRun(seed: usedSeed, truth: truth,
                                 seasonCount: Set(sample.map { "\($0.series)#\($0.season)" }).count)
        lastScannedFolder = "Library sample (test, nothing is renamed)"
        infoMessage = "Test mode: \(built.count) library files from \(benchmark?.seasonCount ?? 0) seasons. Press Match; renaming is switched off. Scan leaves test mode."
    }

    /// Per file: does the found episode equal the one in the file name?
    enum BenchmarkVerdict: String { case correct, wrong, none }

    func verdict(for item: ScanItem) -> BenchmarkVerdict? {
        guard let truth = benchmark?.truth[item.url], hasProposal(item) else { return nil }
        guard let found = episode(for: item) else { return BenchmarkVerdict.none }
        return found.season == truth.season && found.number == truth.episode ? .correct : .wrong
    }

    func benchmarkLines() -> [String] {
        guard let run = benchmark else { return [] }
        var out = ["Test on library files (seed \(run.seed), \(run.truth.count) files, \(run.seasonCount) seasons; "
                   + "only series name and season were given, titles shuffled, file names hidden)"]
        let results = items.compactMap { item -> (ScanItem, SampledFile, BenchmarkVerdict)? in
            guard let truth = run.truth[item.url], let verdict = verdict(for: item) else { return nil }
            return (item, truth, verdict)
        }
        guard !results.isEmpty else { return out + ["Not matched yet (press Match)."] }
        let correct = results.filter { $0.2 == .correct }
        let wrong = results.filter { $0.2 == .wrong }
        let none = results.filter { $0.2 == .none }
        let sure = results.filter { isIncluded($0.0) }
        let sureWrong = sure.filter { $0.2 != .correct }
        out.append("Correct \(correct.count) of \(results.count) (\(correct.count * 100 / results.count) %), wrong \(wrong.count), no result \(none.count)")
        out.append("Pre-checked (would be renamed): \(sure.count), of which wrong or empty: \(sureWrong.count)"
                   + (sureWrong.isEmpty ? " ✓" : "  <- these are the dangerous ones"))
        let unsureRight = results.filter { !isIncluded($0.0) && $0.2 == .correct }
        out.append("Correct but not pre-checked (confidence too low): \(unsureRight.count)")
        for (item, truth, verdict) in results where verdict != .correct {
            let found = episode(for: item).map(\.code) ?? "none"
            out.append("  \(verdict.rawValue.uppercased()): \(item.url.lastPathComponent) -> expected "
                       + String(format: "S%02dE%02d", truth.season, truth.episode) + ", found \(found), "
                       + "confidence \(Int((confidence(for: item) ?? 0) * 100)) %, pre-checked \(isIncluded(item))")
        }
        return out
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

    /// Not while files are scanned, matched or moved, and never for the files of a library sample.
    var canTrash: Bool { !isScanning && !isMatching && !isApplying && benchmark == nil }

    /// Moves the files to the Trash (not deleted for good) and drops them from the list.
    func moveToTrash(_ urls: Set<URL>) {
        guard canTrash else { return }
        var trashed = Set<URL>()
        var failed: [String] = []
        // Only files still in the list: a stale selection never trashes anything else.
        let listed = Set(items.map(\.url))
        for url in urls.filter(listed.contains).sorted(by: { $0.path < $1.path }) {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                trashed.insert(url)
            } catch {
                failed.append(url.lastPathComponent)
            }
        }
        items.removeAll { trashed.contains($0.url) }
        selection.subtract(trashed)
        for url in trashed {
            kindOverrides[url] = nil
            proposals[url] = nil
            episodeProposals[url] = nil
            bestFrames[url] = nil
            placementCache[url] = nil
        }
        if !failed.isEmpty {
            errorMessage = "Could not move to Trash: \(failed.joined(separator: ", "))"
        } else if !trashed.isEmpty {
            infoMessage = trashed.count == 1 ? "Moved 1 file to the Trash." : "Moved \(trashed.count) files to the Trash."
        }
    }

    var movieItems: [ScanItem] { items.filter { kind(of: $0) == .movie } }
    /// A long title on a series disc that nobody typed: it may be a double episode (a pilot in one title).
    func isDoubleCandidate(_ item: ScanItem) -> Bool {
        kindOverrides[item.url] == nil && item.classification?.kind == .unknown
            && item.classification?.reasons.contains { $0.contains("double episode") } == true
    }
    var episodeItems: [ScanItem] { items.filter { kind(of: $0) == .episode || isDoubleCandidate($0) } }
    var hasMatchableItems: Bool { !movieItems.isEmpty || !episodeItems.isEmpty }
    private func isMatched(_ item: ScanItem) -> Bool { proposals[item.url] != nil || episodeProposals[item.url] != nil }
    var unmatchedCount: Int { (movieItems + episodeItems).filter { !isMatched($0) }.count }
    var hasUnmatchedItems: Bool { unmatchedCount > 0 }

    // MARK: - Match

    func matchAll(settings: AppSettings, rematchAll: Bool = false) async {
        guard !isMatching else { return }
        errorMessage = nil
        if rematchAll {
            proposals = [:]
            episodeProposals = [:]
            seriesGroups = [:]
            pendingSeriesChoices = []
        }
        // Files matched before keep their result and their episode; only new or changed files are looked at.
        settledForMatch = Set(items.filter { isMatched($0) }.map(\.url))
        if !rematchAll, !hasUnmatchedItems, hasMatchableItems {
            infoMessage = "Everything is matched already. Use Rematch All to look at the files again."
            settledForMatch = []
            matchPending = false
            return
        }
        isMatching = true
        var stopped = false
        defer {
            isMatching = false
            settledForMatch = []
            // Stopped: the wand stays the next step, so Match can run again.
            matchPending = stopped
            if stopped { statusText = "Match stopped. Finished results are kept, press Match to continue." }
        }
        progress = (0, unmatchedCount)
        timings.removeAll { $0.label != "Scan (ffprobe)" }
        let matchStart = ContinuousClock.now
        if !movieItems.isEmpty {
            let start = ContinuousClock.now
            await matchMovies(settings: settings)
            lap("Movie lookup (TMDB)", since: start, detail: "\(movieItems.count) files")
        }
        if !Task.isCancelled, !episodeItems.isEmpty { await matchEpisodes(settings: settings) }
        stopped = Task.isCancelled
        lap(stopped ? "Match stopped" : "Match total", since: matchStart)
    }

    private func matchMovies(settings: AppSettings) async {
        guard !settings.tmdbKey.isEmpty else {
            errorMessage = TMDBError.missingKey.localizedDescription
            return
        }
        let database = TMDBClient(key: settings.tmdbKey)
        for item in movieItems where !settledForMatch.contains(item.url) {
            if Task.isCancelled { return }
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
                if Task.isCancelled { return }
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

    /// Episode title found in the disc name, per file (TheTVDB episode ID).
    @ObservationIgnored private var labelHints: [URL: Int] = [:]
    @ObservationIgnored private var labelHintSeries: [URL: Int] = [:]
    @ObservationIgnored private var labelHintTitles: [URL: String?] = [:]
    /// Files whose season could not be read from the disc name although it says more than the series.
    @ObservationIgnored private var seasonAssumed: Set<URL> = []
    @ObservationIgnored private var seriesSearchCache: [String: [SeriesCandidate]] = [:]

    private func cachedSeriesMatch(query: String, year: Int?, database: SeriesDatabase) async throws -> [SeriesCandidate] {
        let key = query.lowercased() + "|" + (year.map(String.init) ?? "")
        if let cached = seriesSearchCache[key] { return cached }
        let found = try await SeriesMatcher.match(query: query, year: year, database: database)
        seriesSearchCache[key] = found
        return found
    }

    /// Disc names often say more than the series: "Show - Some Title", "Show Saison 4 DVD 3". Finds the longest
    /// part of the name that TheTVDB knows as a series, reads season and disc from the rest, and looks for an
    /// episode title in what remains. The files get the refined label.
    /// A title classed as a movie that nobody confirmed: the user did not set the type.
    private func isUnconfirmedMovie(_ item: ScanItem) -> Bool {
        kindOverrides[item.url] == nil && item.classification?.kind == .movie
    }

    private func refineLabels(database: SeriesDatabase, library: LibraryIndex) async {
        labelHints = [:]
        labelHintSeries = [:]
        labelHintTitles = [:]
        seasonAssumed = []
        var done: [String: SeriesNameSearch.Resolution?] = [:]
        for item in items where (kind(of: item) == .episode || isUnconfirmedMovie(item)) && !settledForMatch.contains(item.url) {
            if Task.isCancelled { return }
            // A long title that looks like a movie but whose disc name names an episode of a known series.
            let movieCandidate = kind(of: item) != .episode
            let title = Edition.strip(item.label.title)
            let key = title.lowercased() + "|" + (item.label.year.map(String.init) ?? "")
            let resolution: SeriesNameSearch.Resolution?
            if let known = done[key] { resolution = known } else {
                var cache = seriesSearchCache
                resolution = try? await SeriesNameSearch.resolve(title: title, year: item.label.year, database: database,
                                                                 cache: &cache)
                seriesSearchCache = cache
                done[key] = resolution
            }
            guard let resolution else { continue }
            let analysis = LabelRemainder.analyze(resolution.remainder)
            var label = item.label
            label.title = resolution.series
            if label.season == nil { label.season = analysis.season }
            if label.disc == nil { label.disc = analysis.disc }
            if movieCandidate && (analysis.words.isEmpty || label.season != nil) { continue }
            if label.season == nil, !analysis.words.isEmpty {
                // Several series share the name ("Doctor Who" 1963, 2005, 2023): look in the library's one first,
                // then in the best matches, and take the first series that has an episode with that title.
                var order = resolution.candidates
                if let preferred = library.preferredCandidate(for: resolution.series, among: resolution.candidates) {
                    order = [preferred] + order.filter { $0.id != preferred.id }
                }
                var found: (episode: EpisodeInfo, series: SeriesCandidate)?
                for series in order.prefix(4) {
                    let lists = await [try? database.episodes(seriesID: series.id, order: .aired, language: "deu"),
                                       try? database.episodes(seriesID: series.id, order: .aired, language: "eng")].compactMap { $0 }
                    if let episode = TitleHint.resolve(words: analysis.words, in: lists) { found = (episode, series); break }
                }
                if movieCandidate {
                    // Only when the length fits that episode is the file the episode, not a movie.
                    let minutes = (item.info?.duration ?? 0) / 60
                    guard let found, let runtime = found.episode.runtime, runtime > 0, minutes > 0,
                          abs(Double(runtime) - minutes) <= max(5, Double(runtime) * 0.15),
                          let index = items.firstIndex(where: { $0.url == item.url }) else { continue }
                    items[index].classification = Classification(
                        kind: .episode, confidence: 0.85,
                        reasons: ["The disc name names the episode \"\(found.episode.name ?? "")\" of \(resolution.series) and the length fits"])
                }
                if let found {
                    label.season = found.episode.season
                    labelHints[item.url] = found.episode.id
                    labelHintSeries[item.url] = found.series.id
                    labelHintTitles[item.url] = found.episode.name
                } else {
                    seasonAssumed.insert(item.url)
                }
            }
            if label != item.label, let index = items.firstIndex(where: { $0.url == item.url }) { items[index].label = label }
        }
    }

    private func matchEpisodes(settings: AppSettings) async {
        guard !settings.tvdbKey.isEmpty else {
            errorMessage = TVDBError.missingKey.localizedDescription
            return
        }
        let database = TVDBClient(apiKey: settings.tvdbKey)
        let library = LibraryIndex.load(roots: settings.seriesFolders.map { URL(fileURLWithPath: $0) })
        seriesSearchCache = [:]
        await refineLabels(database: database, library: library)
        if Task.isCancelled { return }
        let groups = Dictionary(grouping: episodeItems, by: ScanModel.groupKey(for:))
        for (key, members) in groups.sorted(by: { $0.key < $1.key }) {
            if Task.isCancelled { return }
            // Every file of the group was matched before: nothing to do (the series group is still there).
            if seriesGroups[key] != nil, members.allSatisfy({ settledForMatch.contains($0.url) }) { continue }
            let first = members[0]
            let query = Edition.strip(first.label.title)
            var group = SeriesGroup(key: key, query: query, season: first.label.season ?? 1,
                                    year: first.label.year,
                                    language: SeriesMatcher.language(for: first.quality),
                                    audioLanguage: SeriesMatcher.language(for: first.quality))
            do {
                let searchStart = ContinuousClock.now
                group.candidates = try await cachedSeriesMatch(query: query, year: group.year, database: database)
                for member in members {
                    if let id = labelHints[member.url] {
                        group.hints[member.url.path] = ImageEvidence.FileEvidence(similarity: [id: 1], strength: 0.9)
                    }
                }
                lap("Series search (TheTVDB)", since: searchStart, detail: "\"\(query)\" S\(group.season)")
                group.inLibrary = Set(group.candidates.filter { library.isInLibrary($0, query: query) }.map(\.id))
                let hintSeries = Set(members.compactMap { labelHintSeries[$0.url] })
                // The remembered series may not be among the search results (chosen by ID, link or another name).
                let remembered = settings.rememberedSeries(for: query)
                if let remembered, !group.candidates.contains(where: { $0.id == remembered }),
                   let known = try? await database.series(id: remembered) {
                    group.candidates.insert(known, at: 0)
                }
                if let remembered, group.candidates.contains(where: { $0.id == remembered }) {
                    group.selectedID = remembered
                    group.seriesConfidence = 1
                } else if hintSeries.count == 1, let id = hintSeries.first, group.candidates.contains(where: { $0.id == id }) {
                    // The episode title in the disc name was found in this series.
                    group.selectedID = id
                    group.seriesConfidence = 0.95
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
                if group.candidates.isEmpty {
                    group.error = "No TheTVDB match for \"\(query)\""
                    // The choice window has a search field: let the user look for the series.
                    if !pendingSeriesChoices.contains(key) { pendingSeriesChoices.append(key) }
                }
                // What was read from the files matched before stays: new files are compared next to it.
                if let old = seriesGroups[key], old.selectedID == group.selectedID {
                    group.images = old.images
                    group.credits = old.credits
                    group.creditNames = old.creditNames
                }
                seriesGroups[key] = group
                if group.selectedID != nil {
                    await loadEpisodes(groupKey: key, settings: settings, database: database)
                } else {
                    assignEpisodes(groupKey: key)
                }
            } catch {
                if Task.isCancelled { return }
                group.error = error.localizedDescription
                seriesGroups[key] = group
                if (error as? TVDBError) == .invalidKey {
                    errorMessage = error.localizedDescription
                    return
                }
            }
            progress = (progress.done + members.filter { !settledForMatch.contains($0.url) }.count, progress.total)
        }
    }

    /// The user searched in the choice window: the group's candidates become the results (name, TheTVDB ID or
    /// link). Returns false when nothing was found; the old candidates stay then.
    func searchSeries(_ text: String, groupKey: String, settings: AppSettings) async throws -> Bool {
        let found = try await SeriesLookup.candidates(for: text, database: TVDBClient(apiKey: settings.tvdbKey))
        guard !found.isEmpty, var group = seriesGroups[groupKey] else { return false }
        let library = LibraryIndex.load(roots: settings.seriesFolders.map { URL(fileURLWithPath: $0) })
        group.candidates = found
        group.inLibrary = Set(found.filter { library.isInLibrary($0, query: group.query) }.map(\.id))
        group.error = nil
        seriesGroups[groupKey] = group
        return true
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
        settings.rememberSeries(id, for: group.query)
        await loadEpisodes(groupKey: groupKey, settings: settings, database: TVDBClient(apiKey: settings.tvdbKey))
    }

    private func loadEpisodes(groupKey: String, settings: AppSettings, database: SeriesDatabase) async {
        guard var group = seriesGroups[groupKey], let series = group.selected else { return }
        // A title language chosen for the series wins over the audio of the files.
        group.language = settings.titleLanguage(forSeries: series.id) ?? group.audioLanguage
        var detail = group.query
        do {
            let episodesStart = ContinuousClock.now
            // The aired list always: TMDB's data is keyed by it.
            group.aired = try await database.episodes(seriesID: series.id, order: .aired, language: group.language)
            // A disc name without a season: season 1, unless only another season has episodes this long.
            let members = episodeItems.filter { ScanModel.groupKey(for: $0) == groupKey }
            group.seasonFromLength = false
            if members.allSatisfy({ $0.label.season == nil }) {
                let inferred = members.contains(where: isDoubleCandidate) ? nil : EpisodeAssigner.inferredSeason(
                    episodes: group.aired, durations: members.map { $0.info?.duration ?? 0 })
                group.season = inferred ?? 1
                group.seasonFromLength = inferred != nil
            }
            detail = "\(group.query) S\(group.season)"
            // Remembered per season: some shows (Futurama) number each season by a different scheme.
            let orderKey = ScanModel.orderKey(seriesID: series.id, season: group.season)
            let remembered = settings.seriesOrders[orderKey].flatMap(EpisodeOrder.init(rawValue:))
            let wanted = settings.episodeOrder
            let order: EpisodeOrder = wanted == .auto ? (remembered ?? .aired) : wanted
            group.order = order
            group.episodes = group.aired
            // A media server with TMDB as episode source numbers episodes as TMDB does: name the files the same way.
            var numberedByTMDB = false
            if settings.numberByTMDB, !settings.tmdbKey.isEmpty {
                statusText = "Loading episode details from TMDB…"
                let tmdbStart = ContinuousClock.now
                if let tmdb = try? await TMDBClient(key: settings.tmdbKey).series(tvdbID: series.id, seasons: []), !tmdb.episodes.isEmpty {
                    group.tmdb = tmdb
                    group.aired = tmdb.applyRuntimes(to: group.aired)
                    group.episodes = tmdb.relabel(group.aired)
                    group.order = .aired
                    group.orderNote = "Numbered as on TMDB (the episode source of most media servers)"
                    numberedByTMDB = true
                }
                lap("Episode details (TMDB, all seasons)", since: tmdbStart, detail: detail)
                statusText = nil
            }
            let shiftedFrom = !numberedByTMDB && wanted == .auto ? settings.seriesOrders[orderKey].flatMap(ScanModel.shiftedSeason) : nil
            if numberedByTMDB {
                // Numbers come from TMDB; TheTVDB's aired/DVD order doesn't matter.
            } else if let source = shiftedFrom {
                group.episodes = OrderDetector.shifted(group.aired, source: source, target: group.season)
                group.orderNote = "Season \(group.season) of the library holds TheTVDB's season \(source) (remembered)"
            } else if order == .dvd {
                group.episodes = try await database.episodes(seriesID: series.id, order: .dvd, language: group.language)
                if wanted == .auto { group.orderNote = "Episode order: DVD (remembered for season \(group.season) of this series)" }
            } else if wanted == .auto, remembered == nil {
                if let dvd = try? await database.episodes(seriesID: series.id, order: .dvd, language: group.language),
                   OrderDetector.numberingDiffers(aired: group.aired, dvd: dvd, season: group.season) {
                    // A library season with more episodes than one numbering has can only follow the other.
                    // Only the names of the library files count, they are never analyzed.
                    let named = libraryNamedFiles(group: group, series: series, settings: settings)
                    let top = named.map(\.episode).max() ?? 0
                    let airedCount = group.aired.filter { $0.season == group.season }.count
                    let dvdCount = dvd.filter { $0.season == group.season }.count
                    let titles = OrderDetector.detectByTitles(
                        files: named.map { (group.season, $0.episode, $0.url.lastPathComponent) }, aired: group.aired, dvd: dvd)
                    if let titles {
                        group.order = titles
                        if titles == .dvd { group.episodes = dvd }
                        settings.seriesOrders[orderKey] = titles == .dvd ? "dvd" : "default"
                        let examples = named.prefix(4).map { "S\(String(format: "%02d", group.season))E\(String(format: "%02d", $0.episode))" }
                        group.orderNote = "Episode order: \(titles == .dvd ? "DVD" : "aired"), because the episode titles in the names of the library files "
                            + "(\(examples.joined(separator: ", "))) follow it"
                    } else if top > airedCount, top <= dvdCount {
                        group.episodes = dvd
                        group.order = .dvd
                        settings.seriesOrders[orderKey] = "dvd"
                        group.orderNote = "Episode order: DVD, because the library has episode \(top) of season \(group.season); the aired order has only \(airedCount)"
                    } else if top > dvdCount, top <= airedCount {
                        group.order = .aired
                        settings.seriesOrders[orderKey] = "default"
                        group.orderNote = "Episode order: aired, because the library has episode \(top) of season \(group.season); the DVD order has only \(dvdCount)"
                    } else if group.season != 0 {
                        // The names don't show it and these are disc rips: the DVD order is the likelier one.
                        // Not remembered: the next scan decides again.
                        group.episodes = dvd
                        group.order = .dvd
                        group.orderNote = "Using DVD order: the library file names don't show which numbering the season follows, and these are disc rips. "
                            + "Choose the order in Settings if it is wrong."
                    } else {
                        group.unsettledAlt = dvd
                        group.orderUnsettled = true
                        group.orderNote = "Aired and DVD order differ for this series and nothing in the library shows which one is used: "
                            + "using aired order. Choose the order in Settings if it is wrong."
                    }
                }
            }
            lap("Episode list (TheTVDB)", since: episodesStart, detail: "\(detail), \(group.episodes.count) episodes")
            group.knownEpisodes = libraryKnownEpisodes(group: group, series: series, settings: settings)
            group.error = nil
            // TMDB's runtimes are closer to the real files; its numbering is the aired one.
            if !settings.tmdbKey.isEmpty, !numberedByTMDB {
                statusText = "Loading episode details from TMDB…"
                let tmdbStart = ContinuousClock.now
                defer { lap("Episode details (TMDB)", since: tmdbStart, detail: detail) }
                var seasons: Set<Int> = [group.season, 0]
                let airedByID = Dictionary(group.aired.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for episode in group.episodes + group.altEpisodes where episode.season == group.season {
                    if let counterpart = airedByID[episode.id] { seasons.insert(counterpart.season) }
                }
                group.tmdb = try? await TMDBClient(key: settings.tmdbKey).series(tvdbID: series.id, seasons: Array(seasons).sorted())
                // TMDB keeps some specials under a related series (the 2023 Doctor Who specials): look there for the
                // specials of this one that TMDB has no episode for.
                if var own = group.tmdb {
                    var seen = Set<Int>()
                    let specials = (group.aired + group.episodes + group.altEpisodes).filter { $0.season == 0 && seen.insert($0.id).inserted }
                    if specials.contains(where: { $0.aired != nil && own.episode(for: $0) == nil }) {
                        let client = TMDBClient(key: settings.tmdbKey)
                        // The disc label may be short ("Dr Who"): the series' own name finds the related series of that name.
                        var related = group.candidates
                        if let byName = try? await cachedSeriesMatch(query: Edition.strip(series.name), year: nil, database: database) {
                            related += byName.filter { found in !related.contains { $0.id == found.id } }
                        }
                        let ownName = CreditMatcher.normalize(series.name)
                        let siblings = related.filter { $0.id != series.id && CreditMatcher.normalize($0.name) == ownName }
                        for sibling in siblings.prefix(4) {
                            if Task.isCancelled { return }
                            if let other = try? await client.series(tvdbID: sibling.id, seasons: [0]) {
                                own.adoptForeignSpecials(from: other, for: specials)
                            }
                        }
                        group.tmdb = own
                    }
                }
                if let tmdb = group.tmdb {
                    group.aired = tmdb.applyRuntimes(to: group.aired)
                    let runtimes = Dictionary(group.aired.compactMap { episode in episode.runtime.map { (episode.id, $0) } },
                                              uniquingKeysWith: { first, _ in first })
                    func withRuntimes(_ list: [EpisodeInfo]) -> [EpisodeInfo] {
                        list.map { var episode = $0; if let runtime = runtimes[episode.id] { episode.runtime = runtime }; return episode }
                    }
                    group.episodes = group.order == .dvd || shiftedFrom != nil ? withRuntimes(group.episodes) : group.aired
                    group.altEpisodes = withRuntimes(group.altEpisodes)
                }
                statusText = nil
            }
        } catch {
            if Task.isCancelled { return }
            group.episodes = []
            group.error = error.localizedDescription
        }
        if Task.isCancelled { return }
        seriesGroups[groupKey] = group
        assignEpisodes(groupKey: groupKey)
        // The library test shuffles the title order, so it always reads credits and frames.
        if settings.compareStills || benchmark != nil, !group.episodes.isEmpty {
            let start = ContinuousClock.now
            await compareStills(groupKey: groupKey, settings: settings)
            if Task.isCancelled { return }
            lap("Credits and frames", since: start, detail: detail)
        }
    }

    /// "season:6" stored for a library season that holds TheTVDB's season 6.
    static func shiftedSeason(_ stored: String) -> Int? {
        stored.hasPrefix("season:") ? Int(stored.dropFirst("season:".count)) : nil
    }

    /// Key of a remembered episode order: series and season.
    static func orderKey(seriesID: Int, season: Int) -> String { "\(seriesID)/S\(season)" }

    /// The episodes of this season that the library folder of the series already holds (number → file name).
    private func libraryKnownEpisodes(group: SeriesGroup, series: SeriesCandidate, settings: AppSettings) -> [Int: String] {
        let index = LibraryIndex.load(roots: settings.seriesFolders.map { URL(fileURLWithPath: $0) })
        guard let entry = LibraryEpisodes.entry(in: index, series: series, query: group.query) else { return [:] }
        let scanned = Set(episodeItems.filter { ScanModel.groupKey(for: $0) == group.key }.map(\.url))
        return LibraryEpisodes.known(in: entry.folder, season: group.season, excluding: scanned)
    }

    /// Named files ("S03E17") of this season in the library folder of the series, not the files being scanned.
    private func libraryNamedFiles(group: SeriesGroup, series: SeriesCandidate, settings: AppSettings) -> [(url: URL, episode: Int)] {
        let index = LibraryIndex.load(roots: settings.seriesFolders.map { URL(fileURLWithPath: $0) })
        guard let entry = LibraryEpisodes.entry(in: index, series: series, query: group.query) else { return [] }
        let scanned = Set(episodeItems.filter { ScanModel.groupKey(for: $0) == group.key }.map(\.url))
        var named: [(url: URL, episode: Int)] = []
        for url in Scanner.findVideos(in: entry.folder) where !scanned.contains(url) {
            if let number = LibrarySampler.parseEpisode(fileName: url.lastPathComponent), number.season == group.season {
                named.append((url, number.episode))
            }
        }
        named.sort { $0.episode < $1.episode }
        return named
    }

    /// Looks inside the files: reads the credits and compares frames with the episode stills
    /// of TheTVDB and TMDB. Credits come first; frames are only compared where the credits weren't clear.
    private func compareStills(groupKey: String, settings: AppSettings) async {
        guard let group = seriesGroups[groupKey],
              let ffmpeg = FrameExtractor.locate(nextTo: FFProbe.locate(override: settings.ffprobePath)) else { return }
        let extractor = FrameExtractor(ffmpeg: ffmpeg)
        let members = episodeItems.filter { ScanModel.groupKey(for: $0) == groupKey }
        let durations = members.map { $0.info?.duration ?? 0 }
        // Candidates as the aired list knows them (TMDB's data is keyed by it), from both numberings while
        // the order is still open.
        let airedByID = Dictionary(group.aired.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var candidates = EpisodeAssigner.candidates(season: group.season, episodes: group.episodes, durations: durations)
            .map { airedByID[$0.id] ?? $0 }
        if !group.altEpisodes.isEmpty {
            let known = Set(candidates.map(\.id))
            candidates += EpisodeAssigner.candidates(season: group.season, episodes: group.altEpisodes, durations: durations)
                .filter { !known.contains($0.id) }.map { airedByID[$0.id] ?? $0 }
        }
        // Files that are clearly extras (another audio layout than the rest, or a length far off every candidate)
        // need no key frames or credits.
        let audioOutliers = AudioOutlier.find(Dictionary(members.compactMap { item in
            item.info.flatMap { $0.audio.isEmpty ? nil : (item.url.path, $0.audio) } }, uniquingKeysWith: { first, _ in first }))
        // Files matched before are not read again: their saved credit text only helps to tell regular names apart.
        let settledMembers = members.filter { settledForMatch.contains($0.url) }
        let readable = members.filter { member in
            !settledForMatch.contains(member.url) && (kindOverrides[member.url] == .episode
                || (audioOutliers[member.url.path] == nil
                    && !EpisodeAssigner.clearlyOffLength(duration: member.info?.duration ?? 0, candidates: candidates)))
        }
        let subjects = readable.map { EvidenceSubject(url: $0.url, duration: $0.info?.duration ?? 0) }
        defer { statusText = nil }

        #if canImport(Vision)
        // 1. Credits: "Written by …", "Directed by …" and the cast, matched with TMDB.
        let credits = group.tmdb?.credits(for: candidates) ?? [:]
        var decided = Set<URL>()
        let titles: [Int: String] = candidates.reduce(into: [:]) { if let name = $1.name { $0[$1.id] = name } }
        // Opening credits of every file first, then the end credits (cast) where the opening didn't settle it.
        // Names that turn up in many files (producers, regular cast) are left out: they don't tell episodes apart.
        var texts: [URL: [String]] = [:]
        func ignored(for url: URL, regulars: Set<String>) -> Set<String> {
            regulars.union(CreditMatcher.uncorroborated(
                text: texts[url] ?? [], others: texts.filter { $0.key != url }.map(\.value), credits: credits))
        }
        for (pass, isEnd) in [("opening", false), ("end credits", true)] {
            for member in settledMembers {
                let file = ScanModel.creditTextFile(for: member.url, pass: pass)
                if let saved = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode([String].self, from: $0) }) {
                    texts[member.url, default: []] += saved
                }
            }
            let regulars = CreditMatcher.regulars(texts: Array(texts.values), credits: credits)
            for (index, item) in subjects.enumerated() {
                let lines = texts[item.url] ?? []
                if isEnd, let evidence = CreditMatcher.evidence(CreditMatcher.scores(
                    text: lines, credits: credits, ignoring: ignored(for: item.url, regulars: regulars))),
                   evidence.strength >= 0.6, evidence.tied.isEmpty { continue }
                let name = item.url.lastPathComponent
                // Text read from a file before (same path, size and date) is not read again.
                let textFile = ScanModel.creditTextFile(for: item.url, pass: pass)
                if let saved = (try? Data(contentsOf: textFile)).flatMap({ try? JSONDecoder().decode([String].self, from: $0) }), !saved.isEmpty {
                    texts[item.url] = lines + saved
                    continue
                }
                statusText = "Reading \(pass) of file \(index + 1) of \(subjects.count)…"
                let extractStart = ContinuousClock.now
                let frames = isEnd ? await extractor.endCreditFrames(for: item.url, duration: item.duration)
                                   : await extractor.openingCreditFrames(for: item.url, duration: item.duration)
                // Stopped while reading: the frames may be incomplete, so nothing is kept.
                if Task.isCancelled { return }
                lap("Credits: extract frames", since: extractStart, detail: "\(name), \(pass), \(frames.count) frames")
                let ocrStart = ContinuousClock.now
                let read = await CreditReader.read(frames)
                let found = read.lines
                if Task.isCancelled { return }
                let problem = read.failedFrames > 0 ? ", \(read.failedFrames) of \(frames.count) frames failed: \(read.firstError ?? "?")" : ""
                lap("Credits: text recognition", since: ocrStart, detail: "\(name), \(pass), \(found.count) lines\(problem)")
                texts[item.url] = lines + found
                // An empty result (failed frames, black frames) is not kept: the next run reads the file again.
                if !found.isEmpty {
                    try? FileManager.default.createDirectory(at: textFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? JSONEncoder().encode(found).write(to: textFile)
                }
            }
        }
        let regulars = CreditMatcher.regulars(texts: Array(texts.values), credits: credits)
        for item in subjects {
            let lines = texts[item.url] ?? []
            let scores = CreditMatcher.scores(text: lines, credits: credits, ignoring: ignored(for: item.url, regulars: regulars))
            let evidence = ImageEvidence.FileEvidence.combine(CreditMatcher.evidence(scores),
                                                                TitleMatcher.evidence(text: lines, titles: titles))
            seriesGroups[groupKey]?.credits[item.url.path] = evidence
            seriesGroups[groupKey]?.creditNames[item.url.path] = CreditMatcher.foundNames(text: lines, credits: credits)
                .filter { !regulars.contains(CreditMatcher.normalize($0)) }
            // A tie between two episodes (the parts of a story) is not decided: frames may tell them apart.
            // Only clear credits skip the frames: a medium strength or a close second episode gets the frames compared too.
            if let evidence, evidence.strength >= 0.9, evidence.tied.isEmpty {
                let ordered = evidence.similarity.values.sorted(by: >)
                if ordered.count < 2 || ordered[0] - ordered[1] >= 0.3 { decided.insert(item.url) }
            }
        }
        assignEpisodes(groupKey: groupKey)

        // 2. Frames against stills, for the files the credits didn't settle.
        let open = subjects.filter { !decided.contains($0.url) }
        guard !open.isEmpty else { return }
        var stills: [Int: [URL]] = [:]
        let stillsStart = ContinuousClock.now
        for (index, episode) in candidates.enumerated() {
            if Task.isCancelled { return }
            statusText = "Loading episode stills \(index + 1) of \(candidates.count)…"
            if let url = await stillCache.still(for: episode) { stills[episode.id, default: []].append(url) }
            if !settings.tmdbKey.isEmpty, let tmdb = group.tmdb?.episode(for: episode), let tvID = tmdb.tvID ?? group.tmdb?.tvID,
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
            let keyframes = await extractor.keyframes(for: item.url, duration: item.duration)
            if Task.isCancelled { return }
            lap("Key frames: extract", since: extractStart, detail: "\(item.url.lastPathComponent), \(keyframes.count) frames")
            statusText = "Comparing file \(index + 1) of \(open.count) with episode stills…"
            let compareStart = ContinuousClock.now
            // For a file whose credits tie two episodes, only those two stills matter.
            let tiedIDs = seriesGroups[groupKey]?.credits[item.url.path]?.tied ?? []
            let matches = await VisualMatcher.bestMatches(
                frames: keyframes, stills: tiedIDs.isEmpty ? stills : stills.filter { tiedIDs.contains($0.key) })
            lap("Key frames: compare", since: compareStart, detail: item.url.lastPathComponent)
            bestFrames[item.url] = matches
            distances[item.url.path] = matches.mapValues(\.distance)
        }
        // Tied files: the frames settle the tie directly in the credits evidence (or leave it open).
        var images = ImageEvidence.evaluate(distances.filter { path, _ in seriesGroups[groupKey]?.credits[path]?.tied.isEmpty ?? true })
        for (path, row) in distances {
            guard let credit = seriesGroups[groupKey]?.credits[path], !credit.tied.isEmpty else { continue }
            if let settled = ImageEvidence.resolveTie(tied: credit.tied, distances: row) {
                for (id, value) in settled { seriesGroups[groupKey]?.credits[path]?.similarity[id] = value }
            }
            images[path] = nil
        }
        // Files matched before keep the frame evidence they had.
        var merged = images
        for member in settledMembers { if let old = group.images[member.url.path] { merged[member.url.path] = old } }
        seriesGroups[groupKey]?.images = merged
        #endif
        assignEpisodes(groupKey: groupKey)
    }

    /// Where the credit text of a file is kept between runs.
    private static func creditTextFile(for url: URL, pass: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RipRenamer/CreditText", isDirectory: true)
            .appendingPathComponent(FrameExtractor.cacheKey(for: url) + "-" + pass.replacingOccurrences(of: " ", with: "") + ".json")
    }

    private func assignEpisodes(groupKey: String) {
        guard let group = seriesGroups[groupKey] else { return }
        let members = episodeItems.filter { ScanModel.groupKey(for: $0) == groupKey }
        let files = members.map {
            EpisodeFile(id: $0.url.path, disc: $0.label.disc, titleIndex: $0.label.titleIndex,
                        duration: $0.info?.duration ?? 0, audioTrackCount: $0.info?.audio.count ?? 0,
                        doubleOnly: isDoubleCandidate($0),
                        precedingEpisodes: LibraryEpisodes.leadingRun(group.knownEpisodes))
        }
        let memberPaths = Set(members.map { $0.url.path })
        let outliers = AudioOutlier.find(Dictionary(members.compactMap { item in
                                                        item.info.flatMap { $0.audio.isEmpty ? nil : (item.url.path, $0.audio) } },
                                                    uniquingKeysWith: { first, _ in first }))
        // Files matched in an earlier run keep their episode; it counts as taken for the new ones.
        var pinned: [String: Int] = [:]
        for member in members where settledForMatch.contains(member.url) {
            if let id = episodeProposals[member.url]?.episodeID { pinned[member.url.path] = id }
        }
        let result = EpisodeAssigner.assign(files: files, season: group.season, episodes: group.episodes,
                                            images: group.evidence.filter { memberPaths.contains($0.key) },
                                            outliers: outliers,
                                            userEpisodes: Set(members.filter { kindOverrides[$0.url] == .episode }.map { $0.url.path }),
                                            pinned: pinned)
        // The classifier flags files of the same length, tracks and size as possible duplicates. Episodes of one season
        // often are: when credits or frames point the two files to different episodes, the hint is wrong.
        let evidence = group.evidence
        for item in members where !settledForMatch.contains(item.url) {
            guard let earlierName = items.first(where: { $0.url == item.url })?.classification?.possibleDuplicateOf,
                  let earlier = members.first(where: { $0.url.lastPathComponent == earlierName }),
                  let mine = EpisodeAssigner.topEpisode(evidence, item.url.path),
                  let theirs = EpisodeAssigner.topEpisode(evidence, earlier.url.path), mine != theirs,
                  let index = items.firstIndex(where: { $0.url == item.url }) else { continue }
            items[index].classification?.clearPossibleDuplicate()
        }
        for item in members where !settledForMatch.contains(item.url) {
            let assignment = result[item.url.path]
            if isDoubleCandidate(item), assignment?.episode == nil, assignment?.likelyExtra == true {
                // The combined version of parts that are matched on their own: say so, take no episode.
                episodeProposals[item.url] = EpisodeProposal(
                    groupKey: groupKey, episodeID: nil, include: false, confidence: 0,
                    notes: assignment?.notes ?? [], likelyExtra: true)
                continue
            }
            if isDoubleCandidate(item) {
                // Only a double episode turns such a file into an episode; otherwise it stays untyped.
                guard let first = assignment?.episode, let index = items.firstIndex(where: { $0.url == item.url }) else { continue }
                if let second = assignment?.secondEpisode {
                    items[index].classification = Classification(
                        kind: .episode, confidence: 0.65,
                        reasons: ["Double episode: \(first.code) and \(second.code) (\(Int(((item.info?.duration ?? 0) / 60).rounded())) min)"])
                    episodeProposals[item.url] = EpisodeProposal(
                        groupKey: groupKey, episodeID: first.id, include: false, confidence: 0.65,
                        notes: assignment?.notes ?? [], secondEpisodeID: second.id)
                    continue
                }
                // Its length fits one episode of the list (a pilot that is one episode in this order): a normal episode.
                items[index].classification = Classification(
                    kind: .episode, confidence: 0.75,
                    reasons: ["Long title on a series disc (\(Int(((item.info?.duration ?? 0) / 60).rounded())) min), matched to \(first.code)"])
            }
            var confidence = min(assignment?.confidence ?? 0, group.seriesConfidence)
            var notes = assignment?.notes ?? []
            // Taken from the library already: check it, never pre-select it.
            for episode in [assignment?.episode, assignment?.secondEpisode] {
                if let file = LibraryEpisodes.existingFile(for: episode, season: group.season, known: group.knownEpisodes) {
                    confidence = min(confidence, 0.4)
                    notes.append("Already in library: \(file)")
                }
            }
            // The episode may be right but its number depends on an order nobody confirmed: never rename on its own.
            // Only when the chosen episode would have another number in the other order: the group's note says why.
            if group.orderUnsettled {
                if let episode = assignment?.episode, let other = group.unsettledNumbering(of: episode) {
                    confidence = min(confidence, 0.6)
                    notes.append("The numbering of this season is uncertain (aired \(episode.code), DVD \(other)): check before renaming")
                }
            } else if let orderNote = group.orderNote { notes.append(orderNote) }
            if seasonAssumed.contains(item.url) {
                confidence = min(confidence, 0.6)
                notes.append("The disc name gives no season and no episode title that matches: season \(group.season) is assumed, check it")
                // A guessed season whose episodes are all a different length than the file is no match at all.
                let minutes = (item.info?.duration ?? 0) / 60
                let runtimes = group.episodes.filter { $0.season == group.season }.compactMap(\.runtime).filter { $0 > 0 }
                if minutes > 0, !runtimes.isEmpty, !runtimes.contains(where: { abs(Double($0) - minutes) <= max(5, minutes * 0.15) }) {
                    confidence = min(confidence, 0.3)
                    notes.append("The length of the file (\(Int(minutes.rounded())) min) fits no episode of season \(group.season): "
                                 + "it may be a special or an extra")
                }
            }
            if group.seasonFromLength {
                confidence = min(confidence, 0.6)
                notes.append("The disc name gives no season: season \(group.season) is chosen because only its episodes "
                             + "are as long as the file, check it")
            }
            if let title = labelHintTitles[item.url] ?? nil {
                notes.append("The disc name names the title \"\(title)\"")
            }
            if group.episodes.isEmpty, group.error != nil { notes.removeAll { $0.hasPrefix("TheTVDB lists no episodes") } }
            if group.selected == nil, !group.candidates.isEmpty {
                notes = ["Several series are called \"\(group.query)\": pick one"]
            } else if group.seriesConfidence < Classifier.askThreshold, group.selected != nil {
                notes.insert("Several series fit \"\(group.query)\": check the series", at: 0)
            }
            // A likely extra gets its one clear reason only, not the notes of an episode it is not.
            if assignment?.likelyExtra == true, group.selected != nil { notes = assignment?.notes ?? [] }
            let previous = episodeProposals[item.url]
            episodeProposals[item.url] = EpisodeProposal(
                // A likely extra gets no episode name: the user picks one by hand if it is a real episode.
                groupKey: groupKey, episodeID: assignment?.likelyExtra == true ? nil : assignment?.episode?.id,
                include: assignment?.likelyExtra != true && assignment?.episode != nil && confidence >= Classifier.askThreshold,
                confidence: confidence, notes: notes,
                secondEpisodeID: assignment?.likelyExtra == true ? nil : assignment?.secondEpisode?.id,
                likelyExtra: assignment?.likelyExtra ?? false,
                edition: previous?.editionByHand == true ? previous?.edition ?? "" : assignment?.edition ?? "",
                editionByHand: previous?.editionByHand ?? false,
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

    /// What the table sorts by for a column, in the order of comparison.
    func sortKey(for item: ScanItem, column: SortColumn) -> [SortValue] {
        switch column {
        case .type:
            let kind = kindOverrides[item.url]?.rawValue
                ?? (episodeProposals[item.url]?.likelyExtra == true ? "Extra (likely)" : item.classification?.kind.rawValue)
            return [.text(kind)]
        case .file: return [.text(item.url.lastPathComponent)]
        case .length: return [.number(item.info?.duration)]
        case .newName: return [.text(newName(for: item))]
        case .confidence: return [.number(confidence(for: item))]
        case .video:
            return [.number(TableSorting.resolutionNumber(item.quality?.resolution)), .text(item.quality?.video)]
        case .audio: return [.text(item.quality?.audio)]
        case .language: return [.text(item.quality?.language ?? "English/other")]
        case .notes: return [.text(item.error ?? item.classification?.reasons.joined(separator: "; "))]
        case .destination: return [.text(destinationText(for: item))]
        case .label: return [.text(Format.label(item.label))]
        }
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

    /// Checks or unchecks every row that shows a checkbox, i.e. has a new name.
    func setAllIncluded(_ include: Bool) {
        for item in items where hasProposal(item) && newName(for: item) != nil {
            setIncluded(include, for: item)
        }
    }

    /// State of the "check all" box in the table header (nil: some files checked).
    var checkAllState: Bool? {
        RowChecking.combined(items.filter { hasProposal($0) && newName(for: $0) != nil }.map(isIncluded))
    }

    var hasCheckableItems: Bool {
        items.contains { hasProposal($0) && newName(for: $0) != nil }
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

    // MARK: - Episode title language

    /// The one series all chosen files were matched to.
    func seriesID(of urls: Set<URL>) -> Int? {
        let ids = Set(episodeItems.filter { urls.contains($0.url) }
            .compactMap { seriesGroups[ScanModel.groupKey(for: $0)]?.selectedID })
        return ids.count == 1 ? ids.first : nil
    }

    /// The user chose the language of a series' episode titles (nil: by the audio). Remembered per series;
    /// the titles of matched files change, their episodes stay.
    func setTitleLanguage(_ code: String?, forSeries id: Int, settings: AppSettings) async {
        settings.setTitleLanguage(code, forSeries: id)
        let database = TVDBClient(apiKey: settings.tvdbKey)
        var lists: [String: [EpisodeInfo]] = [:]
        for key in seriesGroups.keys.sorted() {
            guard let group = seriesGroups[key], group.selectedID == id else { continue }
            let language = code ?? group.audioLanguage
            guard language != group.language else { continue }
            if lists[language] == nil {
                lists[language] = try? await database.episodes(seriesID: id, order: .aired, language: language)
            }
            guard let list = lists[language], var current = seriesGroups[key], current.selectedID == id else { continue }
            current.episodes = SeriesMatcher.retitled(current.episodes, with: list)
            current.aired = SeriesMatcher.retitled(current.aired, with: list)
            current.altEpisodes = SeriesMatcher.retitled(current.altEpisodes, with: list)
            current.unsettledAlt = SeriesMatcher.retitled(current.unsettledAlt, with: list)
            current.language = language
            seriesGroups[key] = current
        }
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
            let second = proposal.secondEpisodeID.flatMap { id in group.episodes.first { $0.id == id } }
            return nameBuilder.episodeName(series: series, episode: episode, second: second,
                                           edition: proposal.edition, quality: quality)
        }
        guard let proposal = proposals[item.url], let movie = proposal.selected else { return nil }
        return nameBuilder.movieName(title: movie.title, year: movie.year,
                                     edition: proposal.edition, quality: quality)
    }

    // MARK: - Library placement

    func invalidatePlacements() {
        placerCache = nil
        placementCache = [:]
    }

    private func placer(for settings: AppSettings) -> LibraryPlacer {
        let key = ([settings.newSeriesRoot] + settings.seriesFolders + settings.movieFolders).joined(separator: "|")
        if let cache = placerCache, cache.key == key { return cache.placer }
        let placer = LibraryPlacer(
            seriesRoots: settings.seriesFolders.map { URL(fileURLWithPath: $0) },
            movieRoot: settings.movieFolders.first.map { URL(fileURLWithPath: $0) },
            newSeriesRoot: settings.newSeriesRoot.isEmpty ? nil : URL(fileURLWithPath: settings.newSeriesRoot))
        placerCache = (key, placer)
        placementCache = [:]
        return placer
    }

    /// Where the file goes in the library; nil when files are only renamed in place or nothing is matched.
    func placement(for item: ScanItem) -> Placement? {
        guard let settings = settingsRef, settings.moveToLibrary, let name = newName(for: item) else { return nil }
        let placer = placer(for: settings)
        if let cached = placementCache[item.url], cached.name == name { return cached.placement }
        let placement: Placement
        if episodeProposals[item.url] != nil {
            guard let proposal = episodeProposals[item.url], let group = seriesGroups[proposal.groupKey],
                  let series = group.selected, let episode = episode(for: item) else { return nil }
            placement = placer.placeEpisode(file: item.url, name: name, series: series.name, year: series.year,
                                            tvdbID: series.id, season: episode.season)
        } else {
            guard let movie = proposals[item.url]?.selected else { return nil }
            placement = placer.placeMovie(file: item.url, name: name,
                                          folderName: nameBuilder.movieFolder(name: name, tmdbID: movie.id))
        }
        placementCache[item.url] = (name, placement)
        return placement
    }

    /// True if a file of the placement would land on an existing file.
    func hasConflict(_ placement: Placement) -> Bool {
        placement.operations.contains {
            $0.source.standardizedFileURL != $0.destination.standardizedFileURL
                && FileManager.default.fileExists(atPath: $0.destination.path)
        }
    }

    /// Short destination for the table: "<library folder>/<series>/<season>", "(new)" if it gets created.
    func destinationText(for item: ScanItem) -> String? {
        guard let settings = settingsRef, settings.moveToLibrary, newName(for: item) != nil else { return nil }
        guard let placement = placement(for: item) else { return nil }
        if let problem = placement.problem { return problem }
        let roots = settings.seriesFolders + settings.movieFolders
        var path = placement.folder.path
        if let root = roots.first(where: { path.hasPrefix($0 + "/") }) {
            path = URL(fileURLWithPath: root).lastPathComponent + String(path.dropFirst(root.count))
        }
        let renamed = placement.folderRenames.map { "\($0.source.lastPathComponent) → \($0.destination.lastPathComponent)" }
        return path + (placement.newFolders.isEmpty ? "" : " (new)")
            + (renamed.isEmpty ? "" : " (renames " + renamed.joined(separator: ", ") + ")")
    }

    func destinationIsProblem(for item: ScanItem) -> Bool {
        guard let placement = placement(for: item) else { return false }
        return placement.problem != nil || hasConflict(placement)
    }

    /// Text for the confirmation dialog: what moves where, how much gets copied.
    func applySummary() -> String {
        let operations = plannedOperations
        var lines: [String] = []
        if settingsRef?.moveToLibrary == true {
            let placements = items.filter(isIncluded).compactMap(placement(for:))
            let created = Set(placements.compactMap { $0.newFolders.first?.lastPathComponent })
            if !created.isEmpty { lines.append("New folders: " + created.sorted().prefix(5).joined(separator: ", ")) }
            let renamed = Self.folderRenames(placements).map { "\($0.source.lastPathComponent) → \($0.destination.lastPathComponent)" }
            if !renamed.isEmpty { lines.append("Renamed folders: " + renamed.prefix(5).joined(separator: ", ")) }
            let volumes = Renamer.bytesToCopy(operations)
            if volumes.isEmpty {
                lines.append("Files stay on their volume and are moved instantly.")
            } else {
                let f = ByteCountFormatter()
                let list = volumes.sorted { $0.key < $1.key }.map { "\($0.key) (\(f.string(fromByteCount: $0.value)))" }
                lines.append("Copied, checked and then removed from the inbox: " + list.joined(separator: ", "))
            }
        } else {
            lines.append("Files stay in their folder.")
        }
        lines.append("You can undo the whole run.")
        return lines.joined(separator: "\n")
    }

    func operations(for item: ScanItem) -> [RenameOperation] {
        guard let name = newName(for: item) else { return [] }
        if settingsRef?.moveToLibrary == true {
            return placement(for: item)?.operations ?? []
        }
        if episodeProposals[item.url] != nil {
            return FilePlanner.operations(for: item.url, name: name, in: item.url.deletingLastPathComponent())
        }
        guard let movie = proposals[item.url]?.selected else { return [] }
        // Without library moves, movies get their own folder in the scanned folder.
        let root = URL(fileURLWithPath: lastScannedFolder ?? item.url.deletingLastPathComponent().path)
        return MoviePlanner.operations(for: item.url, name: name,
                                       folderName: nameBuilder.movieFolder(name: name, tmdbID: movie.id),
                                       targetRoot: root)
    }

    var plannedOperations: [RenameOperation] {
        guard benchmark == nil else { return [] } // files of the library sample are never renamed
        let included = items.filter(isIncluded)
        let folders = settingsRef?.moveToLibrary == true ? Self.folderRenames(included.compactMap(placement(for:))) : []
        return folders + included.flatMap(operations(for:))
    }

    /// Series and season folders renamed before files move in: each once, deepest first, so a season folder
    /// is renamed while its series folder still has the old name.
    static func folderRenames(_ placements: [Placement]) -> [RenameOperation] {
        var result: [RenameOperation] = []
        for operation in placements.flatMap(\.folderRenames)
        where !result.contains(where: { $0.source == operation.source && $0.destination == operation.destination }) {
            result.append(operation)
        }
        return result.enumerated().sorted {
            let (a, b) = ($0.element.source.pathComponents.count, $1.element.source.pathComponents.count)
            return a != b ? a > b : $0.offset < $1.offset
        }.map(\.element)
    }

    var problems: [RenameProblem] {
        var result = Renamer.validate(plannedOperations)
        if settingsRef?.moveToLibrary == true, benchmark == nil {
            for item in items.filter(isIncluded) {
                if let text = placement(for: item)?.problem { result.append(.placement("\(item.url.lastPathComponent): \(text)")) }
            }
        }
        return result
    }

    // MARK: - Apply / Undo

    @ObservationIgnored private var launchScanDone = false

    /// Scans the inbox folder once when the app starts. A folder that is not there (volume not mounted)
    /// is skipped with a note in the status line, not an error.
    func scanAtLaunch(settings: AppSettings) {
        guard !launchScanDone else { return }
        launchScanDone = true
        guard settings.scanAtLaunch, items.isEmpty, !isScanning else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: settings.inboxFolder, isDirectory: &isDirectory), isDirectory.boolValue else {
            statusText = "Inbox folder not available (volume not mounted?): scan skipped"
            return
        }
        startScan(settings: settings)
    }

    /// At start: a run whose journal still says "in progress" was cut off (crash, kill, power loss).
    /// Tell the user what is left and offer to delete the unfinished ".partial" copies.
    func checkInterruptedRuns() {
        let runs = renamer.interruptedRuns()
        guard !runs.isEmpty else { return }
        let partials = runs.flatMap { Renamer.partialFiles(of: $0) }
        let moved = runs.reduce(0) { $0 + $1.done.count }
        let alert = NSAlert()
        alert.messageText = "The last run was interrupted"
        var text = "\(moved) files were already moved and Undo can bring them back."
        if partials.isEmpty {
            text += " No unfinished copies were left behind."
        } else {
            let f = ByteCountFormatter()
            let size = partials.reduce(Int64(0)) { $0 + Renamer.fileSize($1) }
            text += " \(partials.count) unfinished copy files (\(f.string(fromByteCount: size))) with the ending .partial were left in the target folders. The original files are still where they were."
            alert.addButton(withTitle: "Delete Unfinished Copies")
            alert.addButton(withTitle: "Keep Them")
        }
        if partials.isEmpty { alert.addButton(withTitle: "OK") }
        alert.informativeText = text
        let answer = alert.runModal()
        if !partials.isEmpty, answer == .alertFirstButtonReturn {
            for file in partials { try? FileManager.default.removeItem(at: file) }
        }
        for run in runs { try? renamer.markHandled(run) }
        canUndo = renamer.lastUndoable() != nil
    }

    func apply(settings: AppSettings) async {
        let operations = plannedOperations
        guard !operations.isEmpty, !isApplying else { return }
        isApplying = true
        let token = CancelToken()
        cancelToken = token
        meter = ThroughputMeter()
        meterStart = Date()
        let renamer = self.renamer
        let report: @Sendable (TransferProgress) -> Void = { [self] progress in
            Task { @MainActor in self.transferProgress = progress }
        }
        let result: Result<RenameJournal, Error> = await Task.detached {
            do {
                return .success(try renamer.apply(operations, cancel: token, progress: report))
            } catch { return .failure(error) }
        }.value
        transferProgress = nil
        cancelToken = nil
        isApplying = false
        switch result {
        case let .success(journal):
            infoMessage = (settings.moveToLibrary ? "Moved " : "Renamed ") + "\(journal.done.count) files. Undo is available."
        case let .failure(error):
            errorMessage = error.localizedDescription
        }
        canUndo = renamer.lastUndoable() != nil
        invalidatePlacements()
        await scan(settings: settings)
    }

    func undoLast(settings: AppSettings) async {
        guard let journal = renamer.lastUndoable(), !isApplying else { return }
        isApplying = true
        let token = CancelToken()
        cancelToken = token
        meter = ThroughputMeter()
        meterStart = Date()
        let renamer = self.renamer
        let report: @Sendable (TransferProgress) -> Void = { [self] progress in
            Task { @MainActor in self.transferProgress = progress }
        }
        let result: Result<RenameJournal, Error> = await Task.detached {
            do {
                return .success(try renamer.undo(journal, cancel: token, progress: report))
            } catch { return .failure(error) }
        }.value
        transferProgress = nil
        cancelToken = nil
        isApplying = false
        switch result {
        case .success: infoMessage = "Restored \(journal.done.count) files to their old places and names."
        case let .failure(error): errorMessage = error.localizedDescription
        }
        canUndo = renamer.lastUndoable() != nil
        invalidatePlacements()
        await scan(settings: settings)
    }
}
