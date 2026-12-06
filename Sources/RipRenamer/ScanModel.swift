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

@MainActor
@Observable
final class ScanModel {
    var items: [ScanItem] = []
    var proposals: [URL: MovieProposal] = [:]
    var isScanning = false
    var isMatching = false
    var progress: (done: Int, total: Int) = (0, 0)
    var errorMessage: String?
    var infoMessage: String?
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

        let result = await Scanner.scan(folder: URL(fileURLWithPath: path), probe: probe) { done, total in
            Task { @MainActor in self.progress = (done, total) }
        }
        items = result
        proposals = proposals.filter { key, _ in result.contains { $0.url == key } }
        lastScannedFolder = path
        if result.isEmpty { errorMessage = "No MKV files in \(path)." }
    }

    // MARK: - Match

    var movieItems: [ScanItem] { items.filter { $0.classification?.kind == .movie } }

    /// Looks up every movie on TMDB and picks the best candidate.
    func matchMovies(settings: AppSettings) async {
        guard !isMatching else { return }
        guard !settings.tmdbKey.isEmpty else {
            errorMessage = TMDBError.missingKey.localizedDescription
            return
        }
        errorMessage = nil
        isMatching = true
        defer { isMatching = false }

        let database = TMDBClient(key: settings.tmdbKey)
        let movies = movieItems
        progress = (0, movies.count)
        for item in movies {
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
                proposal.error = candidates.isEmpty ? "No TMDB match. Search text: \(item.label.title)" : nil
            } catch {
                proposal.error = error.localizedDescription
                if (error as? TMDBError) == .invalidKey {
                    proposals[item.url] = proposal
                    errorMessage = error.localizedDescription
                    return
                }
            }
            proposals[item.url] = proposal
            progress = (progress.done + 1, movies.count)
        }
    }

    func confidence(for item: ScanItem) -> Double? {
        guard let proposal = proposals[item.url], !proposal.candidates.isEmpty else { return nil }
        guard proposal.selectedID == proposal.candidates.first?.id else { return 1 } // chosen by hand
        return MovieMatcher.confidence(proposal.candidates)
    }

    // MARK: - Names

    func newName(for item: ScanItem) -> String? {
        guard let proposal = proposals[item.url], let movie = proposal.selected, let quality = item.quality
        else { return nil }
        return nameBuilder.movieName(title: movie.title, year: movie.year,
                                     edition: proposal.edition, quality: quality)
    }

    func operations(for item: ScanItem) -> [RenameOperation] {
        guard let name = newName(for: item), let movie = proposals[item.url]?.selected else { return [] }
        // Phase 2 renames inside the scanned folder; moving into the library follows in phase 4.
        let root = URL(fileURLWithPath: lastScannedFolder ?? item.url.deletingLastPathComponent().path)
        return MoviePlanner.operations(for: item.url, name: name,
                                       folderName: nameBuilder.movieFolder(name: name, tmdbID: movie.id),
                                       targetRoot: root)
    }

    var plannedOperations: [RenameOperation] {
        items.filter { proposals[$0.url]?.include == true }.flatMap(operations(for:))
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
        let keep = proposals
        await scan(settings: settings)
        proposals = keep.filter { key, _ in items.contains { $0.url == key } }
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
