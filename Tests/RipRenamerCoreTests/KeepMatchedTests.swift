import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct KeepMatchedTests {
    private func season() -> [EpisodeInfo] {
        (1...6).map { EpisodeInfo(id: 900 + $0, season: 1, number: $0, name: "Ep " + String($0), runtime: 44) }
    }

    @Test func pinnedFilesKeepTheirEpisodeAndNewFilesGetOthers() {
        // t00..t02 were matched before as E04..E06 (a disc whose position the new files could also claim by order).
        var files: [EpisodeFile] = []
        for k in 0...4 { files.append(EpisodeFile(id: "t0" + String(k), disc: 1, titleIndex: k, duration: 44 * 60)) }
        let pinned = ["t00": 904, "t01": 905, "t02": 906]
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: season(), images: [:], pinned: pinned)
        #expect(result["t00"]?.episode?.number == 4)
        #expect(result["t01"]?.episode?.number == 5)
        #expect(result["t02"]?.episode?.number == 6)
        let new = [result["t03"]?.episode?.number, result["t04"]?.episode?.number].compactMap { $0 }
        #expect(new.count == 2)
        #expect(Set(new).isDisjoint(with: [4, 5, 6]))
    }

    @Test func withoutPinningTheOrderDecides() {
        var files: [EpisodeFile] = []
        for k in 0...4 { files.append(EpisodeFile(id: "t0" + String(k), disc: 1, titleIndex: k, duration: 44 * 60)) }
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: season(), images: [:])
        #expect(result["t00"]?.episode?.number == 1)
    }

    @Test func aFileIsReusedOnlyWhileSizeAndDateStay() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("keep-" + UUID().uuidString + ".mkv")
        try Data(count: 1000).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let values = try file.resourceValues(forKeys: [.contentModificationDateKey])
        var item = ScanItem(url: file, info: MediaInfo(duration: 60, fileSize: 1000), label: DiscLabelParser.parse("x"),
                            modified: values.contentModificationDate)
        #expect(Scanner.canReuse(item, at: file))
        item.info?.fileSize = 999
        #expect(!Scanner.canReuse(item, at: file))
        item.info?.fileSize = 1000
        item.modified = Date(timeIntervalSince1970: 1)
        #expect(!Scanner.canReuse(item, at: file))
        item.modified = nil
        #expect(!Scanner.canReuse(item, at: file))
    }

    @Test func classifyOnlyTouchesTheListedFiles() {
        func item(_ name: String) -> ScanItem {
            ScanItem(url: URL(fileURLWithPath: "/rips/" + name), info: MediaInfo(duration: 44 * 60, fileSize: 7_000_000_000 + Int64(name.count)),
                     label: DiscLabelParser.parse(name))
        }
        var items = [item("Show_S1D1_t00.mkv"), item("Show_S1D1_t01.mkv")]
        items[0].classification = Classification(kind: .extra, confidence: 0.9, reasons: ["by hand earlier"])
        Scanner.classify(&items, only: [items[1].url])
        #expect(items[0].classification?.reasons == ["by hand earlier"])
        #expect(items[1].classification != nil)
    }
}
