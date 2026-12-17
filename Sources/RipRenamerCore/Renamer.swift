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
    public enum Phase: Sendable, Equatable { case copying, verifying }

    /// Work done and total in bytes. Copying a file counts once, verifying its copy (SHA-256) counts once more.
    public var bytesDone: Int64
    public var bytesTotal: Int64
    public var file: String
    public var phase: Phase = .copying
    /// 1-based position of the file being copied among all files that need copying.
    public var fileIndex: Int = 0
    public var fileCount: Int = 0
    public var fraction: Double { bytesTotal > 0 ? Double(bytesDone) / Double(bytesTotal) : 0 }
}

/// Lets the user stop a run. Checked between chunks while copying.
public final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// Throughput over a sliding window and the time left. Times are passed in, so it can be tested.
public struct ThroughputMeter: Sendable {
    public var window: TimeInterval
    private var samples: [(time: TimeInterval, bytes: Int64)] = []
    private var firstTime: TimeInterval?

    public init(window: TimeInterval = 10) { self.window = window }

    public mutating func add(bytesDone: Int64, at time: TimeInterval) {
        if firstTime == nil { firstTime = time }
        samples.append((time, bytesDone))
        samples.removeAll { time - $0.time > window }
    }

    /// Seconds since the first sample.
    public func measured(at time: TimeInterval) -> TimeInterval { firstTime.map { time - $0 } ?? 0 }

    /// Bytes per second over the window; nil with fewer than two samples or no elapsed time.
    public var bytesPerSecond: Double? {
        guard let first = samples.first, let last = samples.last, last.time > first.time else { return nil }
        return Double(last.bytes - first.bytes) / (last.time - first.time)
    }

    /// Seconds left. nil until `minimumMeasured` seconds have passed or while the speed is zero.
    public func remaining(bytesDone: Int64, bytesTotal: Int64, at time: TimeInterval,
                          minimumMeasured: TimeInterval = 3) -> TimeInterval? {
        guard measured(at: time) >= minimumMeasured, let speed = bytesPerSecond, speed > 0 else { return nil }
        return Double(max(bytesTotal - bytesDone, 0)) / speed
    }

    /// "about 4 min left", "about 45 s left", "about 1 h 5 min left"; rounded.
    public static func describe(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "about \(max(total, 1)) s left" }
        if total < 3600 { return "about \(Int((Double(total) / 60).rounded())) min left" }
        let minutes = Int((Double(total) / 60).rounded())
        return "about \(minutes / 60) h \(minutes % 60) min left"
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
    /// What the run set out to do. Lets the app find leftover ".partial" files after an interruption.
    public var planned: [RenameOperation]?
    /// true while a run is going. A journal that still says true at the next start was interrupted
    /// (crash, kill, power loss). nil in journals from older versions.
    public var inProgress: Bool?

    public init(id: UUID = UUID(), date: Date = Date(), done: [RenameOperation] = [],
                createdFolders: [URL] = [], undoneAt: Date? = nil,
                planned: [RenameOperation]? = nil, inProgress: Bool? = nil) {
        self.planned = planned
        self.inProgress = inProgress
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
    case cancelled(journal: RenameJournal)
    case undoCancelled

    public var errorDescription: String? {
        switch self {
        case let .problems(problems):
            return problems.map(\.description).joined(separator: "\n")
        case let .failed(operation, underlying, journal):
            return "Stopped at \(operation.source.lastPathComponent): \(underlying). "
                + "\(journal.done.count) earlier moves are logged and can be undone."
        case let .cancelled(journal):
            return "Cancelled. \(journal.done.count) files were already moved; Undo brings them back."
        case .undoCancelled:
            return "Cancelled. Some files are already back in their old places; run Undo again to restore the rest."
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
                      fileManager.fileExists(atPath: operation.destination.path),
                      !isCaseOnlyRename(from: operation.source, to: operation.destination) {
                problems.append(.destinationExists(operation.destination))
            }
            // Folders are only ever renamed in place; copying one between volumes is not supported.
            if isDirectory(operation.source, fileManager: fileManager), crossesVolumes(operation, fileManager: fileManager) {
                problems.append(.placement("Folders can only be renamed on the same volume: \(operation.source.lastPathComponent)"))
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

    static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// True if both paths name the same file or folder on disk (same device and inode).
    static func isSameItem(_ a: URL, _ b: URL) -> Bool {
        var sa = stat(), sb = stat()
        guard lstat(a.path, &sa) == 0, lstat(b.path, &sb) == 0 else { return false }
        return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }

    /// A rename that only changes upper/lower case (or Unicode normalization) on a case-insensitive
    /// volume: the destination "exists" because it is the source itself.
    public static func isCaseOnlyRename(from source: URL, to destination: URL) -> Bool {
        let a = source.standardizedFileURL.path, b = destination.standardizedFileURL.path
        guard a != b,
              a.precomposedStringWithCanonicalMapping.lowercased() == b.precomposedStringWithCanonicalMapping.lowercased()
        else { return false }
        return isSameItem(source, destination)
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

    public static func fileSize(_ url: URL) -> Int64 {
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
                      cancel: CancelToken? = nil,
                      progress: (@Sendable (TransferProgress) -> Void)? = nil) throws -> RenameJournal {
        let problems = Renamer.validate(operations, fileManager: fileManager)
        guard problems.isEmpty else { throw RenameError.problems(problems) }

        var journal = RenameJournal(planned: operations, inProgress: true)
        try save(journal)
        var tracker = Renamer.makeTracker(operations, fileManager: fileManager, cancel: cancel, report: progress)
        for operation in operations where operation.source.standardizedFileURL != operation.destination.standardizedFileURL {
            do {
                let folder = operation.destination.deletingLastPathComponent()
                journal.createdFolders += try createFolder(folder, fileManager: fileManager)
                try save(journal)
                try Renamer.transfer(from: operation.source, to: operation.destination,
                                     fileManager: fileManager, tracker: &tracker)
                journal.done.append(operation)
                try save(journal)
            } catch is CancelledTransfer {
                journal.inProgress = false
                try? save(journal)
                throw RenameError.cancelled(journal: journal)
            } catch {
                journal.inProgress = false
                try? save(journal)
                throw RenameError.failed(operation: operation, underlying: error.localizedDescription, journal: journal)
            }
        }
        journal.inProgress = false
        try save(journal)
        return journal
    }

    /// Runs that were cut off (the journal still says "in progress") and not undone since.
    public func interruptedRuns() -> [RenameJournal] {
        loadAll().filter { $0.inProgress == true && $0.undoneAt == nil }
    }

    /// Unfinished copies ("<name>.partial") a run left at its planned destinations.
    public static func partialFiles(of journal: RenameJournal, fileManager: FileManager = .default) -> [URL] {
        (journal.planned ?? []).map { URL(fileURLWithPath: $0.destination.path + ".partial") }
            .filter { fileManager.fileExists(atPath: $0.path) }
    }

    /// Records that the user has seen the interrupted run, so the app does not ask again.
    public func markHandled(_ journal: RenameJournal) throws {
        var handled = journal
        handled.inProgress = false
        try save(handled)
    }

    /// Moves everything back, newest first, and removes folders the run created if they are empty.
    @discardableResult
    public func undo(_ journal: RenameJournal, fileManager: FileManager = .default,
                     cancel: CancelToken? = nil,
                     progress: (@Sendable (TransferProgress) -> Void)? = nil) throws -> RenameJournal {
        var journal = journal
        let back = journal.done.map { RenameOperation(source: $0.destination, destination: $0.source) }
        var tracker = Renamer.makeTracker(back, fileManager: fileManager, cancel: cancel, report: progress)
        for operation in journal.done.reversed() {
            guard fileManager.fileExists(atPath: operation.destination.path) else { continue }
            guard !fileManager.fileExists(atPath: operation.source.path)
                    || Renamer.isCaseOnlyRename(from: operation.destination, to: operation.source) else {
                throw RenameError.problems([.destinationExists(operation.source)])
            }
            try createFolder(operation.source.deletingLastPathComponent(), fileManager: fileManager)
            do {
                try Renamer.transfer(from: operation.destination, to: operation.source,
                                     fileManager: fileManager, tracker: &tracker)
            } catch is CancelledTransfer {
                throw RenameError.undoCancelled
            }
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

    /// Thrown inside a transfer when the user cancelled; the partial file is already removed.
    struct CancelledTransfer: Error {}

    struct ProgressTracker {
        var total: Int64
        var done: Int64 = 0
        var report: (@Sendable (TransferProgress) -> Void)?
        var cancel: CancelToken?
        var phase: TransferProgress.Phase = .copying
        var fileIndex = 0
        var fileCount = 0
        var file = ""
        private var lastReport = Date.distantPast
        /// Callbacks come at most this often (seconds), except for phase changes and the end.
        static let interval: TimeInterval = 0.25

        init(total: Int64, report: (@Sendable (TransferProgress) -> Void)?, cancel: CancelToken? = nil,
             fileCount: Int = 0) {
            self.total = total
            self.report = report
            self.cancel = cancel
            self.fileCount = fileCount
        }

        mutating func add(_ bytes: Int64, file: String) throws {
            if cancel?.isCancelled == true { throw CancelledTransfer() }
            done += bytes
            self.file = file
            emit(force: done >= total)
        }

        mutating func emit(force: Bool) {
            let now = Date()
            guard force || now.timeIntervalSince(lastReport) >= Self.interval else { return }
            lastReport = now
            report?(TransferProgress(bytesDone: min(done, total), bytesTotal: total, file: file,
                                     phase: phase, fileIndex: fileIndex, fileCount: fileCount))
        }
    }

    /// Total work is every copied byte twice: once to copy, once to read the copy back for the checksum.
    static func makeTracker(_ operations: [RenameOperation], fileManager: FileManager, cancel: CancelToken?,
                            report: (@Sendable (TransferProgress) -> Void)?) -> ProgressTracker {
        let crossing = operations.filter { crossesVolumes($0, fileManager: fileManager) }
        let bytes = crossing.reduce(Int64(0)) { $0 + fileSize($1.source) }
        return ProgressTracker(total: bytes * 2, report: report, cancel: cancel, fileCount: crossing.count)
    }

    /// Same volume: a plain move. Other volume: copy to "<name>.partial", compare size and SHA-256,
    /// rename, and only then delete the source. A failed copy leaves the source untouched.
    static func transfer(from source: URL, to destination: URL, fileManager: FileManager,
                         forceCopy: Bool = false, tracker: inout ProgressTracker) throws {
        let crossing = forceCopy || crossesVolumes(RenameOperation(source: source, destination: destination),
                                                    fileManager: fileManager)
        guard crossing else {
            if isCaseOnlyRename(from: source, to: destination) {
                // moveItem refuses because the target "exists"; rename(2) changes the case in place.
                guard rename(source.path, destination.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                return
            }
            try fileManager.moveItem(at: source, to: destination)
            return
        }
        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent(destination.lastPathComponent + ".partial")
        try? fileManager.removeItem(at: partial)
        do {
            let name = source.lastPathComponent
            tracker.fileIndex += 1
            tracker.phase = .copying
            let sourceHash = try copyHashing(from: source, to: partial, name: name, tracker: &tracker)
            let size = fileSize(source)
            guard fileSize(partial) == size else { throw CocoaError(.fileWriteUnknown) }
            tracker.phase = .verifying
            tracker.emit(force: true)
            guard try hash(of: partial, name: name, tracker: &tracker) == sourceHash else {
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
        // One autorelease pool per block: FileHandle hands out autoreleased buffers, and without the pool
        // they pile up until the whole file is done (a 10 GB remux then needs gigabytes of memory).
        var finished = false
        while !finished {
            try autoreleasepool {
                guard let data = try input.read(upToCount: chunk), !data.isEmpty else { finished = true; return }
                hasher.update(data: data)
                try output.write(contentsOf: data)
                try tracker.add(Int64(data.count), file: name)
            }
        }
        try output.synchronize()
        return hasher.finalize()
    }

    private static func hash(of url: URL, name: String, tracker: inout ProgressTracker) throws -> SHA256.Digest {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hasher = SHA256()
        var finished = false
        while !finished {
            try autoreleasepool {
                guard let data = try input.read(upToCount: chunk), !data.isEmpty else { finished = true; return }
                hasher.update(data: data)
                try tracker.add(Int64(data.count), file: name)
            }
        }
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
    /// Pictures that belong to a video by name: "<name>.jpg" and "<name>-thumb.jpg", "<name>-poster.png" etc.
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png"]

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
        where sibling != file {
            let ext = sibling.pathExtension.lowercased()
            let isImage = imageExtensions.contains(ext)
            guard sidecarExtensions.contains(ext) || isImage else { continue }
            let siblingStem = sibling.deletingPathExtension().lastPathComponent
            guard siblingStem == stem || siblingStem.hasPrefix(stem + ".")
                    || (isImage && siblingStem.hasPrefix(stem + "-")) else { continue }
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
