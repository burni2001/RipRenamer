import Foundation

/// One planned move: a file to its new path.
public struct RenameOperation: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var source: URL
    public var destination: URL

    public init(id: UUID = UUID(), source: URL, destination: URL) {
        self.id = id
        self.source = source
        self.destination = destination
    }
}

/// What one "Apply" did, written to disk so it can be undone later.
public struct RenameJournal: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var date: Date
    /// Moves that were done, in order.
    public var done: [RenameOperation]
    /// Folders the run created, so undo can remove them again when empty.
    public var createdFolders: [URL]
    public var undoneAt: Date?

    public init(id: UUID = UUID(), date: Date = Date(), done: [RenameOperation] = [],
                createdFolders: [URL] = [], undoneAt: Date? = nil) {
        self.id = id
        self.date = date
        self.done = done
        self.createdFolders = createdFolders
        self.undoneAt = undoneAt
    }
}

public enum RenameProblem: Equatable, Sendable, CustomStringConvertible {
    case sourceMissing(URL)
    case destinationExists(URL)
    case duplicateDestination(URL)

    public var description: String {
        switch self {
        case let .sourceMissing(url): return "Source is gone: \(url.lastPathComponent)"
        case let .destinationExists(url): return "Already exists, not overwritten: \(url.path)"
        case let .duplicateDestination(url): return "Two files would get the same name: \(url.lastPathComponent)"
        }
    }
}

public enum RenameError: Error, LocalizedError {
    case problems([RenameProblem])
    case failed(operation: RenameOperation, underlying: String, journal: RenameJournal)

    public var errorDescription: String? {
        switch self {
        case let .problems(problems):
            return problems.map(\.description).joined(separator: "\n")
        case let .failed(operation, underlying, journal):
            return "Stopped at \(operation.source.lastPathComponent): \(underlying). "
                + "\(journal.done.count) earlier moves are logged and can be undone."
        }
    }
}

/// Executes rename plans. Never overwrites; every run is logged before and after each move.
public struct Renamer: Sendable {
    public let journalFolder: URL

    public init(journalFolder: URL) {
        self.journalFolder = journalFolder
    }

    /// Default log folder: ~/Library/Application Support/RipRenamer/Journal
    public static func defaultJournalFolder() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("RipRenamer/Journal", isDirectory: true)
    }

    public static func validate(_ operations: [RenameOperation],
                                fileManager: FileManager = .default) -> [RenameProblem] {
        var problems: [RenameProblem] = []
        var seen = Set<String>()
        for operation in operations {
            if !fileManager.fileExists(atPath: operation.source.path) {
                problems.append(.sourceMissing(operation.source))
            }
            let key = operation.destination.standardizedFileURL.path.lowercased()
            if !seen.insert(key).inserted {
                problems.append(.duplicateDestination(operation.destination))
            } else if operation.destination.standardizedFileURL != operation.source.standardizedFileURL,
                      fileManager.fileExists(atPath: operation.destination.path) {
                problems.append(.destinationExists(operation.destination))
            }
        }
        return problems
    }

    /// Moves every file. Stops at the first error; what was done stays logged for undo.
    @discardableResult
    public func apply(_ operations: [RenameOperation], fileManager: FileManager = .default) throws -> RenameJournal {
        let problems = Renamer.validate(operations, fileManager: fileManager)
        guard problems.isEmpty else { throw RenameError.problems(problems) }

        var journal = RenameJournal()
        for operation in operations where operation.source.standardizedFileURL != operation.destination.standardizedFileURL {
            do {
                let folder = operation.destination.deletingLastPathComponent()
                journal.createdFolders += try createFolder(folder, fileManager: fileManager)
                try fileManager.moveItem(at: operation.source, to: operation.destination)
                journal.done.append(operation)
                try save(journal)
            } catch {
                try? save(journal)
                throw RenameError.failed(operation: operation, underlying: error.localizedDescription, journal: journal)
            }
        }
        try save(journal)
        return journal
    }

    /// Moves everything back, newest first, and removes folders the run created if they are empty.
    @discardableResult
    public func undo(_ journal: RenameJournal, fileManager: FileManager = .default) throws -> RenameJournal {
        var journal = journal
        for operation in journal.done.reversed() {
            guard fileManager.fileExists(atPath: operation.destination.path) else { continue }
            guard !fileManager.fileExists(atPath: operation.source.path) else {
                throw RenameError.problems([.destinationExists(operation.source)])
            }
            try createFolder(operation.source.deletingLastPathComponent(), fileManager: fileManager)
            try fileManager.moveItem(at: operation.destination, to: operation.source)
        }
        for folder in journal.createdFolders.reversed() {
            let contents = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? ["?"]
            // Only an empty folder (or one holding Finder's .DS_Store) is removed.
            if contents.allSatisfy({ $0 == ".DS_Store" }) {
                try? fileManager.removeItem(at: folder)
            }
        }
        journal.undoneAt = Date()
        try save(journal)
        return journal
    }

    /// The newest run that was not undone yet.
    public func lastUndoable() -> RenameJournal? {
        loadAll().first { $0.undoneAt == nil && !$0.done.isEmpty }
    }

    /// All logged runs, newest first.
    public func loadAll(fileManager: FileManager = .default) -> [RenameJournal] {
        let files = (try? fileManager.contentsOfDirectory(at: journalFolder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(RenameJournal.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }

    func save(_ journal: RenameJournal) throws {
        try FileManager.default.createDirectory(at: journalFolder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let stamp = ISO8601DateFormatter().string(from: journal.date).replacingOccurrences(of: ":", with: "-")
        let url = journalFolder.appendingPathComponent("\(stamp)-\(journal.id.uuidString.prefix(8)).json")
        try encoder.encode(journal).write(to: url, options: .atomic)
    }

    /// Creates a folder and any missing parents; returns the folders it created, outermost first.
    @discardableResult
    func createFolder(_ folder: URL, fileManager: FileManager) throws -> [URL] {
        var missing: [URL] = []
        var current = folder.standardizedFileURL
        while !fileManager.fileExists(atPath: current.path), current.path != "/" {
            missing.insert(current, at: 0)
            current = current.deletingLastPathComponent()
        }
        for url in missing {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
        }
        return missing
    }
}

public enum FilePlanner {
    /// Subtitle and other files next to a video that share its name and move with it.
    public static let sidecarExtensions: Set<String> = ["srt", "sub", "idx", "ass", "ssa", "sup", "nfo"]

    /// Plans "<folder>/<name>.<ext>" for a video plus its sidecar files ("movie.de.srt" keeps ".de").
    public static func operations(for file: URL, name: String, in folder: URL,
                                  fileManager: FileManager = .default) -> [RenameOperation] {
        var operations = [RenameOperation(
            source: file,
            destination: folder.appendingPathComponent(name).appendingPathExtension(file.pathExtension))]

        let stem = file.deletingPathExtension().lastPathComponent
        let siblings = (try? fileManager.contentsOfDirectory(at: file.deletingLastPathComponent(),
                                                             includingPropertiesForKeys: nil)) ?? []
        for sibling in siblings.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where sibling != file && sidecarExtensions.contains(sibling.pathExtension.lowercased()) {
            let siblingStem = sibling.deletingPathExtension().lastPathComponent
            guard siblingStem == stem || siblingStem.hasPrefix(stem + ".") else { continue }
            let suffix = String(siblingStem.dropFirst(stem.count))
            operations.append(RenameOperation(
                source: sibling,
                destination: folder.appendingPathComponent(name + suffix).appendingPathExtension(sibling.pathExtension)))
        }
        return operations
    }
}

public enum MoviePlanner {
    public static var sidecarExtensions: Set<String> { FilePlanner.sidecarExtensions }

    /// Plans "<targetRoot>/<name> [tmdbid-N]/<name>.mkv" plus matching sidecar files.
    public static func operations(for file: URL, name: String, folderName: String,
                                  targetRoot: URL, fileManager: FileManager = .default) -> [RenameOperation] {
        FilePlanner.operations(for: file, name: name,
                               in: targetRoot.appendingPathComponent(folderName, isDirectory: true),
                               fileManager: fileManager)
    }
}
