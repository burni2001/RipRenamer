import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct LibraryEpisodesTests {
    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rr-lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private let sgu = SeriesCandidate(id: 83237, name: "Stargate Universe", year: 2009)

    @Test func findsTheFolderByIDEvenWhenTheDiscNameIsAnAbbreviation() {
        let folder = URL(fileURLWithPath: "/lib/Stargate Universe (2009) [tvdbid-83237]")
        let index = LibraryIndex(entries: [LibraryIndex.parse(folder), LibraryIndex.parse(URL(fileURLWithPath: "/lib/Futurama"))])
        #expect(LibraryEpisodes.entry(in: index, series: sgu, query: "Sgu")?.folder == folder)
    }

    @Test func findsTheFolderByNameAndYearWithoutID() {
        let folder = URL(fileURLWithPath: "/lib/Stargate Universe (2009)")
        let other = URL(fileURLWithPath: "/lib/Stargate Universe (1999)")
        let index = LibraryIndex(entries: [LibraryIndex.parse(other), LibraryIndex.parse(folder)])
        #expect(LibraryEpisodes.entry(in: index, series: sgu, query: "Sgu")?.folder == folder)
        #expect(LibraryEpisodes.entry(in: LibraryIndex(entries: []), series: sgu, query: "Sgu") == nil)
    }

    @Test func parsesDoubleEpisodeNames() {
        #expect(LibraryEpisodes.parse(fileName: "Show.S01E03E04.mkv")?.episodes == [3, 4])
        #expect(LibraryEpisodes.parse(fileName: "Show - S01E03-E04 - Title.mkv")?.episodes == [3, 4])
        #expect(LibraryEpisodes.parse(fileName: "Show S01E07-08.mkv")?.episodes == [7, 8])
        #expect(LibraryEpisodes.parse(fileName: "Show.S02E05.Title.1080p.mkv")?.episodes == [5])
        #expect(LibraryEpisodes.parse(fileName: "Show 1x04.mkv")?.episodes == [4])
        #expect(LibraryEpisodes.parse(fileName: "movie.mkv") == nil)
    }

    @Test func readsTheKnownEpisodesOfOneSeason() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let season = root.appendingPathComponent("Stargate Universe (2009) [tvdbid-83237]/Season 1")
        let two = root.appendingPathComponent("Stargate Universe (2009) [tvdbid-83237]/Season 2")
        try FileManager.default.createDirectory(at: season, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: two, withIntermediateDirectories: true)
        for name in ["S01E01.Air.mkv", "S01E02.Darkness.mkv", "S01E03E04.Light.mkv"] {
            try Data([0]).write(to: season.appendingPathComponent(name))
        }
        try Data([0]).write(to: two.appendingPathComponent("S02E01.mkv"))
        let known = LibraryEpisodes.known(in: root.appendingPathComponent("Stargate Universe (2009) [tvdbid-83237]"), season: 1)
        #expect(Set(known.keys) == [1, 2, 3, 4])
        #expect(LibraryEpisodes.leadingRun(known) == 4)
        #expect(LibraryEpisodes.summary(known, season: 1) == "S01: E01-E04")
        #expect(LibraryEpisodes.leadingRun([2: "a"]) == 0)
        #expect(LibraryEpisodes.summary([1: "a", 2: "b", 5: "c"], season: 1) == "S01: E01-E02, E05")
    }
}

@Suite struct DiscStartFromLibraryTests {
    private func episodes() -> [EpisodeInfo] {
        (1...10).map { EpisodeInfo(id: 100 + $0, season: 1, number: $0, name: "Episode \($0)", runtime: 44) }
    }

    @Test func discTwoContinuesAfterTheEpisodesInTheLibrary() {
        let files = (0..<6).map { (index: Int) in EpisodeFile(id: "t0\(index)", disc: 2, titleIndex: index, duration: 43 * 60, precedingEpisodes: 4) }
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: episodes())
        #expect((0..<6).map { result["t0\($0)"]?.episode?.number } == [5, 6, 7, 8, 9, 10])
    }

    @Test func existingFileIsFoundForTheChosenEpisode() {
        let known = [3: "S01E03.Light.mkv"]
        let three = EpisodeInfo(id: 103, season: 1, number: 3, name: "Light", runtime: 44)
        #expect(LibraryEpisodes.existingFile(for: three, season: 1, known: known) == "S01E03.Light.mkv")
        #expect(LibraryEpisodes.existingFile(for: three, season: 2, known: known) == nil)
        #expect(LibraryEpisodes.existingFile(for: nil, season: 1, known: known) == nil)
    }
}

@Suite struct OrderFromLibraryTitlesTests {
    private func ep(_ id: Int, _ number: Int, _ name: String) -> EpisodeInfo {
        EpisodeInfo(id: id, season: 1, number: number, name: name, runtime: 44)
    }

    // Stargate Universe: the DVD list has the pilot as one episode, the aired list as three parts.
    private let aired = [(1, "Air (1)"), (2, "Air (2)"), (3, "Air (3)"), (4, "Darkness"), (5, "Light"), (6, "Water")]
    private let dvd = [(1, "Air"), (2, "Darkness"), (3, "Light"), (4, "Water")]

    private func lists() -> ([EpisodeInfo], [EpisodeInfo]) {
        let byName = Dictionary(uniqueKeysWithValues: ["Air", "Air (2)", "Air (3)", "Darkness", "Light", "Water"].enumerated().map { ($1, 10 + $0) })
        return (aired.map { ep(byName[$0.1] ?? 0, $0.0, $0.1) }, dvd.map { ep(byName[$0.1] ?? 0, $0.0, $0.1) })
    }

    @Test func titlesInTheNamesSettleDVDOrder() {
        let (airedList, dvdList) = lists()
        let files = [(1, 1, "Stargate.Universe.2009.S01E01.Air.1080p.mkv"), (1, 2, "Stargate.Universe.2009.S01E02.Darkness.1080p.mkv"),
                     (1, 3, "Stargate.Universe.2009.S01E03.Light.1080p.mkv"), (1, 4, "Stargate.Universe.2009.S01E04.Water.1080p.mkv")]
        #expect(OrderDetector.detectByTitles(files: files, aired: airedList, dvd: dvdList) == .dvd)
    }

    @Test func titlesInTheNamesSettleAiredOrder() {
        let (airedList, dvdList) = lists()
        let files = [(1, 4, "Show - S01E04 - Darkness.mkv"), (1, 5, "Show - S01E05 - Light.mkv"), (1, 6, "Show - S01E06 - Water.mkv")]
        #expect(OrderDetector.detectByTitles(files: files, aired: airedList, dvd: dvdList) == .aired)
    }

    @Test func namesWithoutTitlesDecideNothing() {
        let (airedList, dvdList) = lists()
        let files = [(1, 1, "Show.S01E01.mkv"), (1, 2, "Show.S01E02.mkv"), (1, 3, "Show.S01E03.mkv")]
        #expect(OrderDetector.detectByTitles(files: files, aired: airedList, dvd: dvdList) == nil)
        // The first episode alone is the same title in both lists.
        #expect(OrderDetector.detectByTitles(files: [(1, 1, "Show.S01E01.Air.mkv")], aired: airedList, dvd: dvdList) == nil)
    }
}

@Suite struct SplitVersionTests {
    private func file(_ index: Int, _ minutes: Double, disc: Int = 1) -> EpisodeFile {
        EpisodeFile(id: "/rips/D\(disc)_t0\(index).mkv", disc: disc, titleIndex: index, duration: minutes * 60)
    }

    // Disc 1 of Stargate Universe: three parts and the extended version of the same pilot.
    private var files: [EpisodeFile] { [file(0, 138), file(1, 44), file(2, 45), file(3, 44)] }

    private func dvdList() -> [EpisodeInfo] {
        [EpisodeInfo(id: 1, season: 1, number: 1, name: "Air", runtime: 138)]
            + (2...6).map { EpisodeInfo(id: $0, season: 1, number: $0, name: "Episode \($0)", runtime: 44) }
    }

    private func airedList() -> [EpisodeInfo] {
        [EpisodeInfo(id: 1, season: 1, number: 1, name: "Air (1)", runtime: 44),
         EpisodeInfo(id: 2, season: 1, number: 2, name: "Air (2)", runtime: 45),
         EpisodeInfo(id: 3, season: 1, number: 3, name: "Air (3)", runtime: 44)]
            + (4...8).map { EpisodeInfo(id: $0, season: 1, number: $0, name: "Episode \($0)", runtime: 44) }
    }

    @Test func dvdOrderKeepsTheLongFileAndMakesThePartsExtras() {
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: dvdList())
        #expect(result["/rips/D1_t00.mkv"]?.episode?.number == 1)
        for index in 1...3 {
            let part = result["/rips/D1_t0\(index).mkv"]
            #expect(part?.episode == nil)
            #expect(part?.likelyExtra == true)
            #expect(part?.notes.first?.contains("Part \(index) of D1_t00.mkv (same episode, split version)") == true)
        }
    }

    @Test func airedOrderTakesThePartsAndMakesTheLongFileAnExtra() {
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: airedList())
        #expect([1, 2, 3].map { result["/rips/D1_t0\($0).mkv"]?.episode?.number } == [1, 2, 3])
        let whole = result["/rips/D1_t00.mkv"]
        #expect(whole?.episode == nil)
        #expect(whole?.likelyExtra == true)
        #expect(whole?.notes.first?.contains("Combined version of D1_t01.mkv, D1_t02.mkv, D1_t03.mkv") == true)
    }

    @Test func ordinaryDiscsAreLeftAlone() {
        let episodes = (1...6).map { EpisodeInfo(id: $0, season: 1, number: $0, name: "Episode \($0)", runtime: 44) }
        let plain = (0..<4).map { file($0, 44) }
        #expect(EpisodeAssigner.splitVersions(plain, season: 1, userEpisodes: [], pinned: [:]).isEmpty)
        let result = EpisodeAssigner.assign(files: plain, season: 1, episodes: episodes)
        #expect((0..<4).map { result["/rips/D1_t0\($0).mkv"]?.episode?.number } == [1, 2, 3, 4])
    }

    @Test func ambiguousRunsAreIgnored() {
        // Eight 22-minute episodes and a 44-minute file: many pairs add up to it, so nothing is a split version.
        let many = (0..<8).map { file($0, 22) } + [file(8, 44)]
        #expect(EpisodeAssigner.splitVersions(many, season: 1, userEpisodes: [], pinned: [:]).isEmpty)
    }

    @Test func partsOfOtherDiscsDoNotCount() {
        let mixed = [file(0, 138, disc: 1), file(1, 44, disc: 2), file(2, 45, disc: 2), file(3, 44, disc: 2)]
        #expect(EpisodeAssigner.splitVersions(mixed, season: 1, userEpisodes: [], pinned: [:]).isEmpty)
    }
}
