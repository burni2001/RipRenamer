import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct ScannerTests {
    @Test func containerTitleWinsButIndexComesFromFileName() throws {
        let info = try fixture("doctorwho")
        let item = Scanner.makeItem(url: URL(fileURLWithPath: "/Rips/title_t03.mkv"), info: info)
        #expect(item.label.title == "Doctor Who")
        #expect(item.label.season == 4)
        #expect(item.label.disc == 1)
        #expect(item.label.titleIndex == 3)
    }

    @Test func findsMKVFilesRecursively() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disc = root.appendingPathComponent("DISC_1")
        try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["DISC_1/b_t01.mkv", "DISC_1/a_t00.mkv", "notes.txt"] {
            FileManager.default.createFile(atPath: root.appendingPathComponent(name).path, contents: Data())
        }
        let found = Scanner.findVideos(in: root).map(\.lastPathComponent)
        #expect(found == ["a_t00.mkv", "b_t01.mkv"])
    }
}
