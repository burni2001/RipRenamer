import Foundation
import CryptoKit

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

/// Copy progress for moves between volumes.
public struct TransferProgress: Sendable, Equatable {
    public var bytesDone: Int64
    public var bytesTotal: Int64
    public var file: String
    public var fraction: Double { bytesTotal > 0 ? Double(bytesDone) / Double(bytesTotal) : 0 }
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
    case volumeMissing(String)
    case notEnoughSpace(volume: String, needed: Int64, available: Int64)
    case placement(String)

    public var description: String {
        switch self {
        case let .sourceMissing(url): return "Source is gone: \(url.lastPathComponent)"
        case let .destinationExists(url): return "Already exists, not overwritten: \(url.path)"
        case let .duplicateDestination(url): return "Two files would get the same name: \(url.lastPathComponent)"
        case let .volumeMissing(name): return "The volume \"\(name)\" isn't mounted. Nothing was written."
        case let .notEnoughSpace(volume, needed, available):
            let f = ByteCountFormatter()
            return "Not enough space on \"\(volume)\": \(f.string(fromByteCount: needed)) needed, "
                + "\(f.string(fromByteCount: available)) free."
        case let .placement(text): return text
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
        var missing = Set<String>()
        for operation in operations {
            if let volume = missingVolume(operation.destination, fileManager: fileManager), missing.insert(volume).inserted {
                problems.append(.volumeMissing(volume))
            }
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
        problems += spaceProblems(operations, fileManager: fileManager)
        return problems
    }

    /// Name of the "/Volumes/<name>" volume a path points into when that volume is not mounted.
    static func missingVolume(_ url: URL, fileManager: FileManager) -> String? {
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return nil }
        return fileManager.fileExists(atPath: "/Volumes/" + parts[2]) ? nil : parts[2]
    }

    /// The closest folder of a path that exists.
    static func existingAncestor(_ url: URL, fileManager: FileManager) -> URL {
        var current = url.standardizedFileURL
        while !fileManager.fileExists(atPath: current.path), current.path != "/" {
            current = current.deletingLastPathComponent()
        }
        return current
    }

    static func volumeID(of url: URL) -> AnyHashable? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? AnyHashable
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    /// True if the move has to copy the data (source and destination are on different volumes).
    public static func crossesVolumes(_ operation: RenameOperation, fileManager: FileManager = .default) -> Bool {
        let a = volumeID(of: operation.source)
        let b = volumeID(of: existingAncestor(operation.destination, fileManager: fileManager))
        return a != nil && b != nil && a != b
    }

    /// Total bytes that must be copied, grouped by destination volume name.
    public static func bytesToCopy(_ operations: [RenameOperation], fileManager: FileManager = .default) -> [String: Int64] {
        var result: [String: Int64] = [:]
        for op in operations where crossesVolumes(op, fileManager: fileManager) {
            let anchor = existingAncestor(op.destination, fileManager: fileManager)
            let name = (try? anchor.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? anchor.path
            result[name, default: 0] += fileSize(op.source)
        }
        return result
    }

    static func spaceProblems(_ operations: [RenameOperation], fileManager: FileManager) -> [RenameProblem] {
        var needed: [AnyHashable: (name: String, bytes: Int64, free: Int64)] = [:]
        for op in operations where crossesVolumes(op, fileManager: fileManager) {
            let anchor = existingAncestor(op.destination, fileManager: fileManager)
            guard let id = volumeID(of: anchor) else { continue }
            let values = try? anchor.resourceValues(forKeys: [.volumeNameKey, .volumeAvailableCapacityForImportantUsageKey])
            var entry = needed[id] ?? (values?.volumeName ?? anchor.path,
                                       0, Int64(values?.volumeAvailableCapacityForImportantUsage ?? Int64.max))
            entry.bytes += fileSize(op.source)
            needed[id] = entry
        }
        return needed.values.filter { $0.bytes > $0.free }
            .map { .notEnoughSpace(volume: $0.name, needed: $0.bytes, available: $0.free) }
    }

    /// Moves every file. Stops at the first error; what was done stays logged for undo.
    @discardableResult
    public func apply(_ operations: [RenameOperation], fileManager: FileManager = .default,
                      progress: (@Sendable (TransferProgress) -> Void)? = nil) throws -> RenameJournal {
        let problems = Renamer.validate(operations, fileManager: fileManager)
        guard problems.isEmpty else { throw RenameError.problems(problems) }

        var journal = RenameJournal()
        var tracker = ProgressTracker(total: Renamer.bytesToCopy(operations, fileManager: fileManager).values.reduce(0, +),
                                      report: progress)
        for operation in operations where operation.source.standardizedFileURL != operation.destination.standardizedFileURL {
            do {
                let folder = operation.destination.deletingLastPathComponent()
                journal.createdFolders += try createFolder(folder, fileManager: fileManager)
                try Renamer.transfer(from: operation.source, to: operation.destination,
                                     fileManager: fileManager, tracker: &tracker)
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
    public func undo(_ journal: RenameJournal, fileManager: FileManager = .default,
                     progress: (@Sendable (TransferProgress) -> Void)? = nil) throws -> RenameJournal {
        var journal = journal
        let back = journal.done.map { RenameOperation(source: $0.destination, destination: $0.source) }
        var tracker = ProgressTracker(total: Renamer.bytesToCopy(back, fileManager: fileManager).values.reduce(0, +),
                                      report: progress)
        for operation in journal.done.reversed() {
            guard fileManager.fileExists(atPath: operation.destination.path) else { continue }
            guard !fileManager.fileExists(atPath: operation.source.path) else {
                throw RenameError.problems([.destinationExists(operation.source)])
            }
            try createFolder(operation.source.deletingLastPathComponent(), fileManager: fileManager)
            try Renamer.transfer(from: operation.destination, to: operation.source,
                                 fileManager: fileManager, tracker: &tracker)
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

    // MARK: Transfer

    struct ProgressTracker {
        var total: Int64
        var done: Int64 = 0
        var report: (@Sendable (TransferProgress) -> Void)?
        init(total: Int64, report: (@Sendable (TransferProgress) -> Void)?) { self.total = total; self.report = report }
        mutating func add(_ bytes: Int64, file: String) {
            done += bytes
            report?(TransferProgress(bytesDone: min(done, total), bytesTotal: total, file: file))
        }
    }

    /// Same volume: a plain move. Other volume: copy to "<name>.partial", compare size and SHA-256,
    /// rename, and only then delete the source. A failed copy leaves the source untouched.
    static func transfer(from source: URL, to destination: URL, fileManager: FileManager,
                         forceCopy: Bool = false, tracker: inout ProgressTracker) throws {
        let crossing = forceCopy || crossesVolumes(RenameOperation(source: source, destination: destination),
                                                    fileManager: fileManager)
        guard crossing else {
            try fileManager.moveItem(at: source, to: destination)
            return
        }
        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent(destination.lastPathComponent + ".partial")
        try? fileManager.removeItem(at: partial)
        do {
            let name = source.lastPathComponent
            let sourceHash = try copyHashing(from: source, to: partial, name: name, tracker: &tracker)
            let size = fileSize(source)
            guard fileSize(partial) == size else { throw CocoaError(.fileWriteUnknown) }
            guard try hash(of: partial) == sourceHash else {
                throw NSError(domain: "RipRenamer", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Checksum mismatch after copying \(name)."])
            }
            try fileManager.moveItem(at: partial, to: destination)
        } catch {
            try? fileManager.removeItem(at: partial)
            throw error
        }
        try fileManager.removeItem(at: source)
    }

    private static let chunk = 8 * 1024 * 1024

    private static func copyHashing(from source: URL, to target: URL, name: String,
                                    tracker: inout ProgressTracker) throws -> SHA256.Digest {
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: target)
        defer { try? input.close(); try? output.close() }
        var hasher = SHA256()
        while let data = try input.read(upToCount: chunk), !data.isEmpty {
            hasher.update(data: data)
            try output.write(contentsOf: data)
            tracker.add(Int64(data.count), file: name)
        }
        try output.synchronize()
        return hasher.finalize()
    }

    private static func hash(of url: URL) throws -> SHA256.Digest {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hasher = SHA256()
        while let data = try input.read(upToCount: chunk), !data.isEmpty { hasher.update(data: data) }
        return hasher.finalize()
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
