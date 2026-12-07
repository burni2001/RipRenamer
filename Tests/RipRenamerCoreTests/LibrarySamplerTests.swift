import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct LibrarySamplerTests {
    @Test func parsesEpisodeNumbers() {
        let a = LibrarySampler.parseEpisode(fileName: "Doctor.Who.2005.S01E10.The.Doctor.Dances.2.1080p.BluRay.REMUX.AVC-boe.mkv")
        #expect(a?.season == 1 && a?.episode == 10)
        let b = LibrarySampler.parseEpisode(fileName: "Scrubs 3x04 My Old Lady.mkv")
        #expect(b?.season == 3 && b?.episode == 4)
        #expect(LibrarySampler.parseEpisode(fileName: "Movie.2005.1080p.mkv") == nil)
        #expect(LibrarySampler.parseEpisode(fileName: "Show.S00E164.Special.mkv")?.episode == 164)
    }

    @Test func seriesFromFolders() {
        let a = LibrarySampler.series(of: URL(fileURLWithPath: "/Volumes/Medien/Serien/Doctor Who (2005)/Season 1/x.S01E01.mkv"))
        #expect(a.name == "Doctor Who" && a.year == 2005)
        let b = LibrarySampler.series(of: URL(fileURLWithPath: "/Volumes/Medien/Serien/Scrubs/Staffel 2/x.mkv"))
        #expect(b.name == "Scrubs" && b.year == nil)
        let c = LibrarySampler.series(of: URL(fileURLWithPath: "/Volumes/Medien/Serien/Futurama [tvdbid-73871]/Specials/x.mkv"))
        #expect(c.name == "Futurama")
        let d = LibrarySampler.series(of: URL(fileURLWithPath: "/Volumes/Medien/Serien/Lost/x.S01E01.mkv"))
        #expect(d.name == "Lost")
    }

    @Test func sampleIsDeterministicAndLimited() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sampler-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (series, seasons) in [("Alpha (2001)", 2), ("Beta", 3)] {
            for season in 1...seasons {
                let folder = root.appendingPathComponent("\(series)/Season \(season)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for episode in 1...6 {
                    let name = "\(series).S\(String(format: "%02d", season))E\(String(format: "%02d", episode)).mkv"
                    FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data())
                }
            }
        }
        // A lone file is not a season worth testing.
        let lone = root.appendingPathComponent("Gamma/Season 1")
        try FileManager.default.createDirectory(at: lone, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: lone.appendingPathComponent("Gamma.S01E01.mkv").path, contents: Data())

        let first = LibrarySampler.sample(roots: [root], seasons: 2, maxFilesPerSeason: 4, seed: 7)
        let second = LibrarySampler.sample(roots: [root], seasons: 2, maxFilesPerSeason: 4, seed: 7)
        #expect(first == second)
        #expect(first.count == 8)
        #expect(Set(first.map { "\($0.series)#\($0.season)" }).count == 2)
        #expect(!first.contains { $0.series == "Gamma" })
        let other = LibrarySampler.sample(roots: [root], seasons: 2, maxFilesPerSeason: 4, seed: 8)
        #expect(other.count == 8)
    }

    @Test func sampleFiltersBySeries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sampler-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for series in ["Alpha (2001)", "Beta"] {
            let folder = root.appendingPathComponent("\(series)/Season 1")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for episode in 1...4 {
                let name = "\(series).S01E0\(episode).mkv"
                FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data())
            }
        }
        let onlyBeta = LibrarySampler.sample(roots: [root], seasons: 2, maxFilesPerSeason: 4, seed: 1, series: "beta")
        #expect(!onlyBeta.isEmpty)
        #expect(onlyBeta.allSatisfy { $0.series == "Beta" })
        let unfiltered = LibrarySampler.sample(roots: [root], seasons: 2, maxFilesPerSeason: 4, seed: 1)
        #expect(Set(unfiltered.map(\.series)) == ["Alpha", "Beta"])
    }
}
