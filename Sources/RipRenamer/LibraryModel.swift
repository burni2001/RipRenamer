import SwiftUI
import AppKit
import RipRenamerCore

/// State of the "Rename Library" window: movies already in the library, renamed into the scene scheme.
@MainActor
@Observable
final class LibraryModel {
    static let shared = LibraryModel()

    var root: URL?
    var movies: [LibraryMovie] = []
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

    /// Source, REMUX and edition set by hand, by video path. They survive a rescan.
    struct Manual: Equatable {
        var source: String?
        var remux: Bool?
        var edition: String?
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

    var operations: [RenameOperation] { LibraryRenamer.operations(movies) }
    var folderCount: Int { movies.filter(\.willRename).compactMap(\.folderOperation).count }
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
        panel.message = "Choose your movie library folder, or a single movie folder."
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
        guard !settings.tmdbKey.isEmpty else {
            errorMessage = TMDBError.missingKey.localizedDescription
            return
        }
        guard let ffprobe = FFProbe.locate(override: settings.ffprobePath) else {
            errorMessage = "ffprobe was not found. Set its path in Settings."
            return
        }
        isWorking = true
        defer { isWorking = false }
        selection = []
        let found = await Task.detached { LibraryRenamer.discover(root: root) }.value
        movies = found.map { movie in
            var movie = movie
            if let set = manual[movie.video.path] {
                movie.sourceOverride = set.source
                movie.remuxOverride = set.remux
                movie.editionOverride = set.edition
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

    private func builder(_ settings: AppSettings) -> SceneNameBuilder {
        SceneNameBuilder(tag: settings.releaseTag, options: settings.sceneOptions)
    }

    func replan(settings: AppSettings) {
        movies = LibraryRenamer.plan(movies, builder: builder(settings))
    }

    // MARK: - Row actions

    func setIncluded(_ value: Bool, for id: URL) {
        guard let index = movies.firstIndex(where: { $0.id == id }) else { return }
        movies[index].include = value
    }

    func setSkipped(_ value: Bool, for ids: Set<URL>, settings: AppSettings) {
        for index in movies.indices where ids.contains(movies[index].id) {
            movies[index].skipped = value
            movies[index].include = nil
        }
        replan(settings: settings)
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

    private func update(_ ids: Set<URL>, settings: AppSettings, _ change: (inout LibraryMovie) -> Void) {
        for index in movies.indices where ids.contains(movies[index].id) {
            change(&movies[index])
            let movie = movies[index]
            manual[movie.video.path] = Manual(source: movie.sourceOverride, remux: movie.remuxOverride,
                                              edition: movie.editionOverride)
        }
        replan(settings: settings)
    }

    /// nil goes back to the source from the old name, REMUX included.
    func setSource(_ source: String?, for ids: Set<URL>, settings: AppSettings) {
        update(ids, settings: settings) {
            $0.sourceOverride = source.map(SceneNameBuilder.sceneTitle).flatMap { $0.isEmpty ? nil : $0 }
            if source == nil { $0.remuxOverride = nil }
        }
    }

    func setRemux(_ remux: Bool, for ids: Set<URL>, settings: AppSettings) {
        update(ids, settings: settings) { $0.remuxOverride = remux }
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

    func reportText() -> String { LibraryRenamer.report(movies, root: root) }

    func copyReport() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reportText(), forType: .string)
        infoMessage = "Copied the preview of \(movies.count) movies."
    }
}
