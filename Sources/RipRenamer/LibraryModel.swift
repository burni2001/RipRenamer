import SwiftUI
import AppKit
import RipRenamerCore

/// State of the "Rename Library" window: movies already in the library, renamed into the scene scheme.
@MainActor
@Observable
final class LibraryModel {
    static let shared = LibraryModel()

    enum Mode { case movies, series }

    var root: URL?
    var mode = Mode.movies
    var movies: [LibraryMovie] = []
    var series: [LibrarySeries] = []
    var entries: [LibraryEntry] = []
    /// Series folders whose TheTVDB match is ambiguous, waiting for the user's choice.
    var pendingSeriesChoices: [URL] = []
    var selection = Set<URL>()
    var showChangesOnly = true
    var isWorking = false
    var progress: (done: Int, total: Int) = (0, 0)
    var errorMessage: String?
    var infoMessage: String?
    /// The run this window did last, for its Undo button.
    var lastJournal: RenameJournal?
    /// Movies still waiting for ffprobe and TMDB.
    var pending = Set<URL>()

    /// Source, REMUX, edition and release tag set by hand, by video path. They survive a rescan.
    struct Manual: Equatable {
        var source: String?
        var remux: Bool?
        var edition: String?
        var tag: ReleaseTagChoice?
    }
    @ObservationIgnored private var manual: [String: Manual] = [:]
    static let recentEditionsKey = "recentEditionTags"

    @ObservationIgnored let renamer = Renamer(journalFolder: Renamer.defaultJournalFolder())
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Called after a rename or undo, so the main window can update its own Undo button.
    @ObservationIgnored var onJournalChange: (() -> Void)?

    var visibleMovies: [LibraryMovie] {
        showChangesOnly ? movies.filter { $0.status != .unchanged } : movies
    }

    var visibleEntries: [LibraryEntry] {
        showChangesOnly ? entries.filter { $0.status != .unchanged } : entries
    }

    var isEmpty: Bool { mode == .movies ? movies.isEmpty : entries.isEmpty }

    var operations: [RenameOperation] {
        mode == .movies ? LibraryRenamer.operations(movies) : LibrarySeriesRenamer.operations(entries)
    }
    var folderCount: Int {
        mode == .movies ? movies.filter(\.willRename).compactMap(\.folderOperation).count
                        : entries.filter { $0.willRename && $0.kind != .episode && !$0.operations.isEmpty }.count
    }
    var fileCount: Int { operations.count - folderCount }

    var canUndo: Bool {
        guard let id = lastJournal?.id else { return false }
        return renamer.lastUndoable()?.id == id
    }

    // MARK: - Folder

    /// Asks for a library folder or a single movie folder and reads it.
    @discardableResult
    func chooseFolder(settings: AppSettings) -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a movie or series library folder, one movie, one series or one season."
        if let root { panel.directoryURL = root } else if let first = settings.movieFolders.first {
            panel.directoryURL = URL(fileURLWithPath: first)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        start(root: url, settings: settings)
        return true
    }

    func start(root: URL, settings: AppSettings) {
        task?.cancel()
        self.root = root
        lastJournal = nil
        let old = task
        task = Task {
            await old?.value
            await scan(settings: settings)
        }
    }

    func rescan(settings: AppSettings) {
        guard root != nil, !isWorking else { return }
        task = Task { await scan(settings: settings) }
    }

    func stop() { task?.cancel() }

    private func scan(settings: AppSettings) async {
        guard let root else { return }
        errorMessage = nil
        guard let ffprobe = FFProbe.locate(override: settings.ffprobePath) else {
            errorMessage = "ffprobe was not found. Set its path in Settings."
            return
        }
        isWorking = true
        defer { isWorking = false }
        selection = []
        mode = await Task.detached { Self.looksLikeSeries(root, settings: settings.seriesFolders, movies: settings.movieFolders) }.value
            ? .series : .movies
        movies = []
        entries = []
        series = []
        pendingSeriesChoices = []
        if mode == .series {
            await scanSeries(root: root, settings: settings, ffprobe: ffprobe)
            return
        }
        guard !settings.tmdbKey.isEmpty else {
            errorMessage = TMDBError.missingKey.localizedDescription
            return
        }
        let found = await Task.detached { LibraryRenamer.discover(root: root) }.value
        movies = found.map { movie in
            var movie = movie
            if let set = manual[movie.video.path] {
                movie.sourceOverride = set.source
                movie.remuxOverride = set.remux
                movie.editionOverride = set.edition
                movie.tagOverride = set.tag
            }
            return movie
        }
        pending = Set(found.map(\.id))
        defer { pending = [] }
        replan(settings: settings)
        progress = (0, found.count)
        let database = TMDBClient(key: settings.tmdbKey)
        let probe: LibraryRenamer.Probe = { try await ffprobe.probe($0) }
        for movie in found {
            if Task.isCancelled { break }
            do {
                guard let current = movies.first(where: { $0.id == movie.id }) else { continue }
                let done = try await LibraryRenamer.recognize(current, probe: probe, database: database)
                // Only this row is planned now; the check against the other rows runs once at the end.
                if let index = movies.firstIndex(where: { $0.id == done.id }) {
                    movies[index] = LibraryRenamer.planOne(done, builder: builder(settings))
                }
            } catch {
                errorMessage = error.localizedDescription
                break
            }
            pending.remove(movie.id)
            progress.done += 1
        }
        replan(settings: settings)
        if found.isEmpty { infoMessage = "No movies found in \(root.lastPathComponent)." }
    }

    /// Series when the folder lies in a series root from Settings, movies when in a movie root;
    /// otherwise when most videos below it carry an episode code.
    nonisolated static func looksLikeSeries(_ root: URL, settings seriesRoots: [String], movies movieRoots: [String]) -> Bool {
        let path = root.standardizedFileURL.path
        func inside(_ roots: [String]) -> Bool {
            roots.contains { base in
                let base = URL(fileURLWithPath: base).standardizedFileURL.path
                return path == base || path.hasPrefix(base + "/")
            }
        }
        if inside(seriesRoots) { return true }
        if inside(movieRoots) { return false }
        return LibrarySeriesRenamer.episodeShare(below: root) >= 0.5
    }

    // MARK: - Series

    private func scanSeries(root: URL, settings: AppSettings, ffprobe: FFProbe) async {
        guard !settings.tvdbKey.isEmpty else {
            errorMessage = TVDBError.missingKey.localizedDescription
            return
        }
        let roots = (settings.seriesFolders + settings.movieFolders).map { URL(fileURLWithPath: $0) }
        let found = await Task.detached { LibrarySeriesRenamer.discover(root: root, protected: roots) }.value
        series = found.series
        entries = found.entries.map { entry in
            var entry = entry
            if let set = manual[entry.url.path] {
                entry.sourceOverride = set.source
                entry.remuxOverride = set.remux
                entry.tagOverride = set.tag
            }
            return entry
        }
        pending = Set(entries.filter { $0.kind == .episode }.map(\.id))
        defer { pending = [] }
        replan(settings: settings)
        progress = (0, pending.count)
        let database = TVDBClient(apiKey: settings.tvdbKey)
        for show in found.series {
            if Task.isCancelled { break }
            // Read the files first: the audio decides the language of the episode titles.
            for index in entries.indices where entries[index].kind == .episode
                && LibraryRenamer.key(entries[index].seriesFolder) == LibraryRenamer.key(show.folder) {
                if Task.isCancelled { break }
                entries[index].info = try? await ffprobe.probe(entries[index].url)
                pending.remove(entries[index].id)
                progress.done += 1
            }
            do {
                let recognized = try await LibrarySeriesRenamer.recognize(
                    show, rememberedID: settings.seriesChoices[show.name.lowercased()], database: database)
                setSeries(recognized)
                if recognized.selected != nil {
                    if recognized.confidence < Classifier.askThreshold, recognized.candidates.count > 1 {
                        pendingSeriesChoices.append(recognized.folder)
                    }
                    await loadEpisodes(for: recognized.folder, settings: settings, database: database)
                }
            } catch {
                errorMessage = error.localizedDescription
                break
            }
            // Only this series' rows now; the check against all other rows runs once at the end.
            let current = series.first { $0.id == show.id }
            let builder = builder(settings)
            for index in entries.indices
            where LibraryRenamer.key(entries[index].seriesFolder) == LibraryRenamer.key(show.folder) {
                entries[index] = LibrarySeriesRenamer.planOne(entries[index], series: current, builder: builder)
            }
        }
        replan(settings: settings)
        if found.series.isEmpty { infoMessage = "No series found in \(root.lastPathComponent)." }
    }

    private func setSeries(_ show: LibrarySeries) {
        if let index = series.firstIndex(where: { $0.id == show.id }) { series[index] = show }
    }

    /// Episode lists per season, in the order the library follows.
    private func loadEpisodes(for folder: URL, settings: AppSettings, database: SeriesDatabase) async {
        guard var show = series.first(where: { $0.id == folder }), let candidate = show.selected else { return }
        defer {
            // The user may have picked another series meanwhile: only keep lists for the one still chosen.
            if var current = series.first(where: { $0.id == folder }), current.selectedID == candidate.id {
                current.episodes = show.episodes
                current.orderNotes = show.orderNotes
                current.unsureSeasons = show.unsureSeasons
                current.titles = show.titles
                current.titleLanguage = show.titleLanguage
                current.notes += show.notes.filter { !current.notes.contains($0) }
                setSeries(current)
            }
        }
        let files = entries.filter { $0.kind == .episode && LibraryRenamer.key($0.seriesFolder) == LibraryRenamer.key(folder) }
        let quality = files.compactMap(\.info).first.map(Quality.init)
        // A title language chosen for the series wins over the audio of the files.
        let chosen = settings.titleLanguage(forSeries: candidate.id)
        let language = SeriesMatcher.language(for: quality, chosen: chosen)
        // Titles in every language the files need: each file is named in its own audio's language
        // (or the chosen one). The others still help to recognize the order from the old file names.
        let languages = Set(files.compactMap(\.info).map { SeriesMatcher.language(for: Quality($0)) }).union([language])
        show.titleLanguage = chosen
        show.titles = [:]
        show.episodes = [:]
        show.orderNotes = [:]
        show.unsureSeasons = []
        do {
            var aired = try await database.episodes(seriesID: candidate.id, order: .aired, language: language)
            show.titles[language] = Dictionary(aired.compactMap { e in e.name.map { (e.id, $0) } }, uniquingKeysWith: { a, _ in a })
            for other in languages where other != language {
                if let list = try? await database.episodes(seriesID: candidate.id, order: .aired, language: other) {
                    show.titles[other] = Dictionary(list.compactMap { e in e.name.map { (e.id, $0) } }, uniquingKeysWith: { a, _ in a })
                }
            }
            var otherTitles: [Int: [String]] = [:]
            for (lang, titles) in show.titles where lang != language {
                for (id, title) in titles { otherTitles[id, default: []].append(title) }
            }
            if settings.numberByTMDB, !settings.tmdbKey.isEmpty,
               let tmdb = try? await TMDBClient(key: settings.tmdbKey).series(tvdbID: candidate.id, seasons: []),
               !tmdb.episodes.isEmpty {
                // Media servers with TMDB as episode source number episodes as TMDB does.
                aired = tmdb.relabel(tmdb.applyRuntimes(to: aired))
                for season in Set(aired.map(\.season)) {
                    show.episodes[season] = aired.filter { $0.season == season }
                    show.orderNotes[season] = "Numbered as on TMDB"
                }
            } else {
                var dvd: [EpisodeInfo]?
                let seasons = Set(files.compactMap(\.parsed.season))
                for season in seasons.sorted() {
                    let remembered = settings.seriesOrders["\(candidate.id)/S\(season)"]
                    if dvd == nil, settings.episodeOrder != .aired, remembered != "default" {
                        dvd = try? await database.episodes(seriesID: candidate.id, order: .dvd, language: language)
                    }
                    let chosen = LibrarySeriesRenamer.chooseOrder(
                        season: season, files: files.map(\.parsed).filter { $0.season == season },
                        setting: settings.episodeOrder, remembered: remembered, aired: aired, dvd: dvd,
                        otherTitles: otherTitles)
                    show.episodes[season] = chosen.episodes.filter { $0.season == season }
                    if let note = chosen.note { show.orderNotes[season] = note }
                    if chosen.unsure { show.unsureSeasons.insert(season) }
                }
            }
        } catch {
            show.notes.append("Episodes could not be loaded: \(error.localizedDescription)")
        }
    }

    /// The user picked a series (from the choice sheet or by TheTVDB ID): remembered for this name.
    func chooseSeries(_ candidate: SeriesCandidate, for folder: URL, settings: AppSettings, sure: Bool = true) async {
        pendingSeriesChoices.removeAll { $0 == folder }
        guard var show = series.first(where: { $0.id == folder }) else { return }
        var candidate = candidate
        candidate.score = 1
        show.candidates.removeAll { $0.id == candidate.id }
        show.candidates.insert(candidate, at: 0)
        show.selectedID = candidate.id
        show.confidence = sure ? 1 : 0.5
        show.notes = sure ? [] : ["Name and year taken from the folder: TheTVDB ID \(candidate.id) is not among the search results"]
        show.skipped = false
        setSeries(show)
        settings.seriesChoices[show.name.lowercased()] = candidate.id
        // The scan may still be running for other series: leave its working state alone.
        let wasWorking = isWorking
        isWorking = true
        await loadEpisodes(for: folder, settings: settings, database: TVDBClient(apiKey: settings.tvdbKey))
        isWorking = wasWorking
        replan(settings: settings)
    }

    /// The user chose the language of a series' episode titles (nil: by the audio of each file). Remembered per series.
    func setTitleLanguage(_ code: String?, for folder: URL, settings: AppSettings) async {
        guard var show = series.first(where: { $0.id == folder }), let id = show.selectedID else { return }
        settings.setTitleLanguage(code, forSeries: id)
        show.titleLanguage = code
        setSeries(show)
        if let code, show.titles[code] == nil {
            let wasWorking = isWorking
            isWorking = true
            if let list = try? await TVDBClient(apiKey: settings.tvdbKey).episodes(seriesID: id, order: .aired, language: code),
               var current = series.first(where: { $0.id == folder }), current.selectedID == id {
                current.titles[code] = Dictionary(list.compactMap { e in e.name.map { (e.id, $0) } }, uniquingKeysWith: { a, _ in a })
                setSeries(current)
            }
            isWorking = wasWorking
        }
        replan(settings: settings)
    }

    func skipSeriesChoice(_ folder: URL, settings: AppSettings) {
        pendingSeriesChoices.removeAll { $0 == folder }
    }

    /// Looks up a TheTVDB ID the user typed.
    func useTVDBID(_ id: Int, for folder: URL, settings: AppSettings) async {
        guard let show = series.first(where: { $0.id == folder }) else { return }
        let known = show.candidates.first { $0.id == id }
        await chooseSeries(known ?? SeriesCandidate(id: id, name: show.name, year: show.year, score: 0.5),
                           for: folder, settings: settings, sure: known != nil)
    }

    private func builder(_ settings: AppSettings) -> SceneNameBuilder {
        SceneNameBuilder(tag: settings.releaseTag, options: settings.sceneOptions)
    }

    func replan(settings: AppSettings) {
        if mode == .movies {
            movies = LibraryRenamer.plan(movies, builder: builder(settings))
        } else {
            entries = LibrarySeriesRenamer.plan(series: series, entries: entries, builder: builder(settings))
        }
    }

    // MARK: - Row actions

    func setIncluded(_ value: Bool, for id: URL) {
        if let index = movies.firstIndex(where: { $0.id == id }) { movies[index].include = value }
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].include = value }
    }

    func setSkipped(_ value: Bool, for ids: Set<URL>, settings: AppSettings) {
        for index in movies.indices where ids.contains(movies[index].id) {
            movies[index].skipped = value
            movies[index].include = nil
        }
        for index in entries.indices where ids.contains(entries[index].id) {
            entries[index].skipped = value
            entries[index].include = nil
        }
        replan(settings: settings)
    }

    func isSkipped(_ id: URL) -> Bool {
        movies.first { $0.id == id }?.skipped ?? entries.first { $0.id == id }?.skipped ?? false
    }

    func choose(_ candidate: MovieCandidate, for id: URL, settings: AppSettings) {
        guard let index = movies.firstIndex(where: { $0.id == id }) else { return }
        movies[index] = LibraryRenamer.choose(candidate, for: movies[index])
        replan(settings: settings)
    }

    /// Looks up a TMDB ID the user typed and uses that movie for the row.
    func useTMDBID(_ id: Int, for movieID: URL, settings: AppSettings) async {
        guard let movie = movies.first(where: { $0.id == movieID }) else { return }
        let language = MovieMatcher.language(for: movie.info.map(Quality.init))
        do {
            let details = try await TMDBClient(key: settings.tmdbKey).movieDetails(id: id, language: language)
            choose(MovieCandidate(id: details.id, title: details.title, originalTitle: details.originalTitle,
                                  year: details.year, runtime: details.runtime, score: 1),
                   for: movieID, settings: settings)
        } catch {
            errorMessage = "TMDB ID \(id): \(error.localizedDescription)"
        }
    }

    // MARK: - Source and edition by hand

    private func update(_ ids: Set<URL>, settings: AppSettings, _ change: (inout LibraryMovie) -> Void,
                        episodes: ((inout LibraryEntry) -> Void)? = nil) {
        for index in movies.indices where ids.contains(movies[index].id) {
            change(&movies[index])
            let movie = movies[index]
            manual[movie.video.path] = Manual(source: movie.sourceOverride, remux: movie.remuxOverride,
                                              edition: movie.editionOverride, tag: movie.tagOverride)
        }
        if let episodes {
            for index in entries.indices where ids.contains(entries[index].id) && entries[index].kind == .episode {
                episodes(&entries[index])
                let entry = entries[index]
                manual[entry.url.path] = Manual(source: entry.sourceOverride, remux: entry.remuxOverride,
                                                tag: entry.tagOverride)
            }
        }
        replan(settings: settings)
    }

    /// nil goes back to the source from the old name, REMUX included.
    func setSource(_ source: String?, for ids: Set<URL>, settings: AppSettings) {
        let value = source.map(SceneNameBuilder.sceneTitle).flatMap { $0.isEmpty ? nil : $0 }
        update(ids, settings: settings, {
            $0.sourceOverride = value
            if source == nil { $0.remuxOverride = nil }
        }, episodes: {
            $0.sourceOverride = value
            if source == nil { $0.remuxOverride = nil }
        })
    }

    /// Leaves source and REMUX out of the new name.
    func removeSource(for ids: Set<URL>, settings: AppSettings) {
        update(ids, settings: settings, {
            $0.sourceOverride = ""
            $0.remuxOverride = nil
        }, episodes: {
            $0.sourceOverride = ""
            $0.remuxOverride = nil
        })
    }

    func setRemux(_ remux: Bool, for ids: Set<URL>, settings: AppSettings) {
        update(ids, settings: settings, { $0.remuxOverride = remux }, episodes: { $0.remuxOverride = remux })
    }

    /// Effective source and REMUX of the chosen rows, for the checkmarks in the menu.
    func sources(of ids: Set<URL>, settings: AppSettings) -> [(source: String?, remux: Bool)] {
        let builder = builder(settings)
        return movies.filter { ids.contains($0.id) }.map { ($0.effectiveSource, $0.effectiveRemux(builder)) }
            + entries.filter { ids.contains($0.id) && $0.kind == .episode }.map { ($0.effectiveSource, $0.effectiveRemux(builder)) }
    }

    /// Free text like "Grindhouse, 35mm Scan"; empty removes the edition, nil goes back to the old name's.
    func setEdition(_ text: String?, for ids: Set<URL>, settings: AppSettings) {
        let edition = text.map(SceneNameBuilder.sceneTitle)
        update(ids, settings: settings) { $0.editionOverride = edition }
        if let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            var recent = recentEditions.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
            recent.insert(text, at: 0)
            UserDefaults.standard.set(Array(recent.prefix(10)), forKey: Self.recentEditionsKey)
        }
    }

    var recentEditions: [String] { UserDefaults.standard.stringArray(forKey: Self.recentEditionsKey) ?? [] }

    /// nil goes back to the automatic rule.
    func setTag(_ choice: ReleaseTagChoice?, for ids: Set<URL>, settings: AppSettings) {
        update(ids, settings: settings, { $0.tagOverride = choice }, episodes: { $0.tagOverride = choice })
    }

    /// Release tag choices of the chosen movies and episodes, for the checkmarks in the menu.
    func tags(of ids: Set<URL>) -> [ReleaseTagChoice?] {
        movies.filter { ids.contains($0.id) }.map(\.tagOverride)
            + entries.filter { ids.contains($0.id) && $0.kind == .episode }.map(\.tagOverride)
    }

    // MARK: - Check all

    /// Checks or unchecks every checkable row the table shows ("Show changes only" respected).
    /// State of the "check all" box in the table header (nil: some rows checked).
    var checkAllState: Bool? {
        mode == .movies
            ? RowChecking.state(of: movies, visible: Set(visibleMovies.map(\.id)), pending: pending)
            : RowChecking.state(of: entries, visible: Set(visibleEntries.map(\.id)), pending: pending)
    }

    func setAllIncluded(_ value: Bool) {
        if mode == .movies {
            RowChecking.setAll(value, in: &movies, visible: Set(visibleMovies.map(\.id)), pending: pending)
        } else {
            RowChecking.setAll(value, in: &entries, visible: Set(visibleEntries.map(\.id)), pending: pending)
        }
    }

    // MARK: - Rename and undo

    func apply(settings: AppSettings) async {
        let operations = self.operations
        guard !operations.isEmpty, !isWorking else { return }
        isWorking = true
        let renamer = self.renamer
        let result: Result<RenameJournal, Error> = await Task.detached {
            do { return .success(try renamer.apply(operations)) } catch { return .failure(error) }
        }.value
        isWorking = false
        switch result {
        case let .success(journal):
            lastJournal = journal
            infoMessage = "Renamed \(journal.done.count) files and folders. Undo is available."
            followRoot(journal.done, back: false)
        case let .failure(error):
            errorMessage = error.localizedDescription
            if case let .failed(_, _, journal) = error as? RenameError { lastJournal = journal; followRoot(journal.done, back: false) }
        }
        onJournalChange?()
        rescan(settings: settings)
    }

    func undo(settings: AppSettings) async {
        guard let journal = lastJournal, canUndo, !isWorking else { return }
        isWorking = true
        let renamer = self.renamer
        let result: Result<RenameJournal, Error> = await Task.detached {
            do { return .success(try renamer.undo(journal)) } catch { return .failure(error) }
        }.value
        isWorking = false
        switch result {
        case .success:
            infoMessage = "Restored \(journal.done.count) old names."
            followRoot(journal.done, back: true)
            lastJournal = nil
        case let .failure(error):
            errorMessage = error.localizedDescription
        }
        onJournalChange?()
        rescan(settings: settings)
    }

    /// The chosen folder may itself be a movie folder that was renamed: keep pointing at it.
    private func followRoot(_ done: [RenameOperation], back: Bool) {
        guard let root else { return }
        let key = root.standardizedFileURL.path
        for op in done {
            let from = back ? op.destination : op.source
            let to = back ? op.source : op.destination
            if from.standardizedFileURL.path == key { self.root = to; return }
        }
    }

    // MARK: - Report

    func reportText() -> String {
        mode == .movies ? LibraryRenamer.report(movies, root: root)
                        : LibrarySeriesRenamer.report(series: series, entries: entries, root: root)
    }

    func copyReport() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reportText(), forType: .string)
        infoMessage = "Copied the preview."
    }
}
