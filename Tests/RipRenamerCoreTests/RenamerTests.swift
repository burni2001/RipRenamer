import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct RenamerTests {
    let root: URL
    let renamer: Renamer

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RenamerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        renamer = Renamer(journalFolder: root.appendingPathComponent("journal"))
    }

    func makeFile(_ name: String) -> URL {
        let url = root.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data(name.utf8))
        return url
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    @Test func applyAndUndoWithSidecar() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let movie = makeFile("THE_MATRIX_t00.mkv")
        _ = makeFile("THE_MATRIX_t00.de.srt")
        _ = makeFile("OTHER_t01.srt")

        let operations = MoviePlanner.operations(for: movie, name: "The.Matrix.1999-boe",
                                                 folderName: "The.Matrix.1999-boe [tmdbid-603]", targetRoot: root)
        #expect(operations.count == 2)

        try renamer.apply(operations)
        #expect(exists("The.Matrix.1999-boe [tmdbid-603]/The.Matrix.1999-boe.mkv"))
        #expect(exists("The.Matrix.1999-boe [tmdbid-603]/The.Matrix.1999-boe.de.srt"))
        #expect(!exists("THE_MATRIX_t00.mkv"))
        #expect(exists("OTHER_t01.srt"))

        let journal = try #require(renamer.lastUndoable())
        #expect(journal.done.count == 2)

        try renamer.undo(journal)
        #expect(exists("THE_MATRIX_t00.mkv"))
        #expect(exists("THE_MATRIX_t00.de.srt"))
        #expect(!exists("The.Matrix.1999-boe [tmdbid-603]"))
        #expect(renamer.lastUndoable() == nil)
    }

    @Test func neverOverwrites() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = makeFile("a.mkv")
        let target = makeFile("b.mkv")
        let operations = [RenameOperation(source: source, destination: target)]
        #expect(Renamer.validate(operations) == [.destinationExists(target)])
        #expect(throws: RenameError.self) { try renamer.apply(operations) }
        #expect(String(decoding: try Data(contentsOf: target), as: UTF8.self) == "b.mkv")
    }

    @Test func duplicateDestinations() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = makeFile("a.mkv")
        let second = makeFile("b.mkv")
        let target = root.appendingPathComponent("same.mkv")
        let problems = Renamer.validate([RenameOperation(source: first, destination: target),
                                         RenameOperation(source: second, destination: target)])
        #expect(problems == [.duplicateDestination(target)])
    }
}
