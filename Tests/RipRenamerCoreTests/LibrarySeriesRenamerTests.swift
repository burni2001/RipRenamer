import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct EpisodeNameParserTests {
    @Test func episodeCodes() {
        #expect(EpisodeNameParser.parse("Doctor.Who.2005.S01E02.The.End.of.the.World.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe")
                == ParsedEpisodeName(season: 1, episode: 2, titleHint: "The End of the World", source: "BluRay", remux: true, group: "boe"))
        #expect(EpisodeNameParser.parse("Futurama - 1x07 - My Three Suns").season == 1)
        #expect(EpisodeNameParser.parse("Futurama - 1x07 - My Three Suns").episode == 7)
        #expect(EpisodeNameParser.parse("Show.S03E05E06.German.720p.HDTV.x264-GRP")
                == ParsedEpisodeName(season: 3, episode: 5, endEpisode: 6, source: "HDTV", encoded: true, group: "GRP"))
        #expect(EpisodeNameParser.parse("Show S01E01-E02").endEpisode == 2)
        #expect(EpisodeNameParser.parse("Show S01E01-02").endEpisode == 2)
        // A resolution is no episode number.
        #expect(EpisodeNameParser.parse("Show.S01E01.1080p.BluRay").endEpisode == nil)
        #expect(EpisodeNameParser.parse("Show.Video.1920x1080.mkv").episode == nil)
        #expect(EpisodeNameParser.parse("Folge 7").episode == nil)
    }

    @Test func seasonFolders() {
        #expect(EpisodeNameParser.season(ofFolder: "Season 1") == 1)
        #expect(EpisodeNameParser.season(ofFolder: "Season 01") == 1)
        #expect(EpisodeNameParser.season(ofFolder: "Staffel 2") == 2)
        #expect(EpisodeNameParser.season(ofFolder: "Series 3") == 3)
        #expect(EpisodeNameParser.season(ofFolder: "S04") == 4)
        #expect(EpisodeNameParser.season(ofFolder: "Doctor Who - Staffel 5") == 5)
        #expect(EpisodeNameParser.season(ofFolder: "Specials") == 0)
        #expect(EpisodeNameParser.season(ofFolder: "Extras") == nil)
        #expect(EpisodeNameParser.season(ofFolder: "Doctor Who (2005)") == nil)
        #expect(EpisodeNameParser.seasonFolderName(0) == "Specials")
    }

    @Test func seriesFolders() {
        #expect(EpisodeNameParser.series(folder: "Doctor Who (2005) [tvdbid-78804]") == ("Doctor Who", 2005, 78804))
        #expect(EpisodeNameParser.series(folder: "Futurama") == ("Futurama", nil, nil))
    }
}

@Suite struct LibrarySeriesRenamerTests {
    let root: URL
    let renamer: Renamer
    let builder = SceneNameBuilder()
    static let info = MediaInfo(duration: 45 * 60, video: [VideoTrack(codec: "h264", width: 1920, height: 1080)],
                                audio: [AudioTrack(codec: "dts", profile: "DTS-HD MA", channels: 6, language: "ger"),
                                        AudioTrack(codec: "dts", profile: "DTS-HD MA", channels: 6, language: "eng")])
    static let quality = "German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1"

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LibrarySeriesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        renamer = Renamer(journalFolder: root.appendingPathComponent(".journal"))
    }

    @discardableResult
    func makeFile(_ path: String) -> URL {
        let url = root.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 1, count: 10))
        return url
    }

    func names(in path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(path).path)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted()
    }

    func episodes(_ season: Int, _ titles: [String]) -> [EpisodeInfo] {
        titles.enumerated().map { EpisodeInfo(id: season * 100 + $0.offset + 1, season: season, number: $0.offset + 1, name: $0.element) }
    }

    /// Recognized state without network: series picked, episodes loaded, files probed.
    func recognized(_ found: (series: [LibrarySeries], entries: [LibraryEntry]), id: Int = 78804, name: String = "Doctor Who",
                    year: Int? = 2005, confidence: Double = 1,
                    seasons: [Int: [EpisodeInfo]]) -> ([LibrarySeries], [LibraryEntry]) {
        let series = found.series.map { show -> LibrarySeries in
            var show = show
            show.candidates = [SeriesCandidate(id: id, name: name, year: year, score: confidence)]
            show.selectedID = id
            show.confidence = confidence
            show.episodes = seasons
            return show
        }
        let entries = found.entries.map { entry -> LibraryEntry in
            var entry = entry
            if entry.kind == .episode { entry.info = Self.info }
            return entry
        }
        return (series, entries)
    }

    @Test func discoversRootsSeriesAndSeasons() {
        defer { try? FileManager.default.removeItem(at: root) }
        makeFile("Doctor Who/Staffel 1/Doctor.Who.S01E01.mkv")
        makeFile("Doctor Who/Staffel 1/Doctor.Who.S01E02.mkv")
        makeFile("Doctor Who/Specials/Doctor.Who.S00E01.mkv")
        makeFile("Doctor Who/Extras/Making of.mkv")
        makeFile("Futurama/Futurama - 1x01.mkv")
        makeFile("Notes/readme.txt")

        let all = LibrarySeriesRenamer.discover(root: root)
        #expect(all.series.map(\.name).sorted() == ["Doctor Who", "Futurama"])
        #expect(all.entries.filter { $0.kind == .episode }.count == 4)
        #expect(all.entries.filter { $0.kind == .season }.count == 2)
        #expect(LibrarySeriesRenamer.episodeShare(below: root) == 1)

        let one = LibrarySeriesRenamer.discover(root: root.appendingPathComponent("Doctor Who"))
        #expect(one.series.count == 1 && one.series[0].renameFolder)
        #expect(one.entries.contains { $0.kind == .series })

        // A library root from Settings is never renamed, even with a stray episode in it.
        makeFile("Stray.S01E01.mkv")
        let protected = LibrarySeriesRenamer.discover(root: root, protected: [root])
        #expect(!protected.entries.contains { $0.kind == .series && $0.url.standardizedFileURL == root.standardizedFileURL })
        #expect(LibrarySeriesRenamer.discover(root: root).entries.contains { $0.kind == .series && $0.url.standardizedFileURL == root.standardizedFileURL })

        let season = LibrarySeriesRenamer.discover(root: root.appendingPathComponent("Doctor Who/Staffel 1"))
        #expect(season.series.count == 1 && !season.series[0].renameFolder)
        #expect(!season.entries.contains { $0.kind == .series })
        #expect(season.entries.filter { $0.kind == .episode }.count == 2)
    }

    @Test func planRenameAndUndo() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        makeFile("Doctor Who/Staffel 01/Doctor.Who.S01E01.German.DL.1080p.BluRay.REMUX-boe.mkv")
        makeFile("Doctor Who/Staffel 01/Doctor.Who.S01E01.German.DL.1080p.BluRay.REMUX-boe.de.srt")
        makeFile("Doctor Who/Staffel 01/Doctor.Who.S01E02E03.German.DL.1080p.BluRay.x264-SPARKS.mkv")
        makeFile("Doctor Who/Specials/Doctor.Who.S00E01.German.DL.1080p.BluRay.REMUX-boe.mkv")
        let (series, entries) = recognized(LibrarySeriesRenamer.discover(root: root),
                                           seasons: [1: episodes(1, ["Rose", "The End of the World (1)", "The End of the World (2)"]),
                                                     0: episodes(0, ["The Christmas Invasion"])])
        let planned = LibrarySeriesRenamer.plan(series: series, entries: entries, builder: builder)
        #expect(planned.first { $0.url.lastPathComponent == "Specials" }?.status == .unchanged)
        #expect(planned.filter { $0.url.lastPathComponent != "Specials" }.allSatisfy { $0.status == .rename })
        let e2 = try #require(planned.first { $0.parsed.endEpisode == 3 })
        #expect(e2.newName == "Doctor.Who.2005.S01E02E03.The.End.of.the.World.German.DL.1080p.BluRay.AVC.DTS-HD.MA.5.1-SPARKS.mkv")

        let journal = try renamer.apply(LibrarySeriesRenamer.operations(planned))
        let show = "Doctor Who (2005) [tvdbid-78804]"
        #expect(names(in: "") == [show])
        #expect(names(in: show) == ["Season 1", "Specials"])
        #expect(names(in: "\(show)/Season 1") == [
            "Doctor.Who.2005.S01E01.Rose.\(Self.quality)-boe.de.srt",
            "Doctor.Who.2005.S01E01.Rose.\(Self.quality)-boe.mkv",
            "Doctor.Who.2005.S01E02E03.The.End.of.the.World.German.DL.1080p.BluRay.AVC.DTS-HD.MA.5.1-SPARKS.mkv"])

        try renamer.undo(journal)
        #expect(names(in: "") == ["Doctor Who"])
        #expect(names(in: "Doctor Who") == ["Specials", "Staffel 01"])
        #expect(names(in: "Doctor Who/Staffel 01").count == 3)
    }

    @Test func seasonsAndSeriesThatWouldMergeAreConflicts() {
        defer { try? FileManager.default.removeItem(at: root) }
        makeFile("Show/Season 1/Show.S01E01.BluRay-boe.mkv")
        makeFile("Show/Staffel 1/Show.S01E02.BluRay-boe.mkv")
        makeFile("Show (2005)/Season 2/Show.S02E01.BluRay-boe.mkv")
        let (series, entries) = recognized(LibrarySeriesRenamer.discover(root: root), id: 1, name: "Show",
                                           seasons: [1: episodes(1, ["A", "B"]), 2: episodes(2, ["C"])])
        let planned = LibrarySeriesRenamer.plan(series: series, entries: entries, builder: builder)
        // "Staffel 1" would become the existing "Season 1": never merged.
        #expect(planned.first { $0.url.lastPathComponent == "Staffel 1" }?.status == .conflict)
        // Both series folders would become "Show (2005) [tvdbid-1]".
        #expect(planned.filter { $0.kind == .series }.allSatisfy { $0.status == .conflict })
        // Episodes are renamed all the same.
        #expect(planned.filter { $0.kind == .episode }.allSatisfy { $0.status == .rename })
    }

    @Test func rowsThatNeedALook() {
        defer { try? FileManager.default.removeItem(at: root) }
        makeFile("Show/Season 1/Show.S01E09.BluRay-boe.mkv")      // not on TheTVDB
        makeFile("Show/Season 1/Show - Pilot.mkv")                 // no number
        makeFile("Show/Season 2/Show.S01E01.BluRay-boe.mkv")       // folder says season 2
        makeFile("Show/Season 1/Show.S01E02.mkv")                  // source guessed
        let (series, entries) = recognized(LibrarySeriesRenamer.discover(root: root), id: 1, name: "Show", year: nil,
                                           seasons: [1: episodes(1, ["A", "B"])])
        let planned = LibrarySeriesRenamer.plan(series: series, entries: entries, builder: builder)
        let episodes = planned.filter { $0.kind == .episode }
        #expect(episodes.count == 4)
        #expect(episodes.allSatisfy { $0.status == .check && !$0.willRename })

        var weak = series
        weak[0].confidence = 0.5
        let unsure = LibrarySeriesRenamer.plan(series: weak, entries: entries, builder: builder)
        #expect(unsure.first { $0.kind == .series }?.status == .check)
    }

    @Test func orderFromTheLibrary() {
        let aired = episodes(1, ["A", "B", "C"])
        // Same episodes (same IDs), numbered differently on the DVDs, plus one more.
        let dvd = [EpisodeInfo(id: 103, season: 1, number: 1, name: "C"), EpisodeInfo(id: 101, season: 1, number: 2, name: "A"),
                   EpisodeInfo(id: 102, season: 1, number: 3, name: "B"), EpisodeInfo(id: 104, season: 1, number: 4, name: "D")]
        func order(_ files: [ParsedEpisodeName], setting: EpisodeOrder = .auto, remembered: String? = nil)
            -> (episodes: [EpisodeInfo], note: String?, unsure: Bool) {
            LibrarySeriesRenamer.chooseOrder(season: 1, files: files, setting: setting, remembered: remembered, aired: aired, dvd: dvd)
        }
        #expect(order([ParsedEpisodeName(season: 1, episode: 4)]).episodes == dvd)
        #expect(order([ParsedEpisodeName(season: 1, episode: 1, titleHint: "C")]).episodes == dvd)
        #expect(order([ParsedEpisodeName(season: 1, episode: 1, titleHint: "A")]).episodes == aired)
        #expect(order([ParsedEpisodeName(season: 1, episode: 1)]).unsure)
        #expect(order([], remembered: "dvd").episodes == dvd)
        #expect(order([], setting: .aired, remembered: "dvd").episodes == aired)
    }

    @Test func recognizesByIDOrSearch() async throws {
        let database = FakeSeriesDatabase(results: [
            "Doctor Who|2005": [SeriesCandidate(id: 78804, name: "Doctor Who", year: 2005)],
            "Doctor Who|-": [SeriesCandidate(id: 76107, name: "Doctor Who", year: 1963),
                             SeriesCandidate(id: 78804, name: "Doctor Who", year: 2005)]])
        let byYear = try await LibrarySeriesRenamer.recognize(
            LibrarySeries(folder: root, renameFolder: true, name: "Doctor Who", year: 2005, tvdbID: nil),
            rememberedID: nil, database: database)
        #expect(byYear.selectedID == 78804 && byYear.confidence >= Classifier.askThreshold)
        let ambiguous = try await LibrarySeriesRenamer.recognize(
            LibrarySeries(folder: root, renameFolder: true, name: "Doctor Who", year: nil, tvdbID: nil),
            rememberedID: nil, database: database)
        #expect(ambiguous.confidence < Classifier.askThreshold)
        let byID = try await LibrarySeriesRenamer.recognize(
            LibrarySeries(folder: root, renameFolder: true, name: "Doctor Who", year: nil, tvdbID: 78804),
            rememberedID: nil, database: database)
        #expect(byID.selectedID == 78804 && byID.confidence == 1)
        // An ID the search doesn't list: kept, but only from the folder, so not sure.
        let unknownID = try await LibrarySeriesRenamer.recognize(
            LibrarySeries(folder: root, renameFolder: true, name: "Doctor Who", year: nil, tvdbID: 99),
            rememberedID: nil, database: database)
        #expect(unknownID.selectedID == 99 && unknownID.confidence < Classifier.askThreshold && !unknownID.notes.isEmpty)
    }

    /// Regression: files named by the rip flow must stay unchanged, also in a series that mixes
    /// English-only files (sorted first) with German rips.
    @Test func ripNamedEpisodesStayUnchanged() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let show = SeriesCandidate(id: 78804, name: "Doctor Who", year: 2005)
        let english = MediaInfo(duration: 45 * 60, video: [VideoTrack(codec: "h264", width: 1920, height: 1080)],
                                audio: [AudioTrack(codec: "ac3", channels: 6, language: "eng")])
        let airedEN = [EpisodeInfo(id: 1, season: 1, number: 1, name: "Rose"),
                       EpisodeInfo(id: 2, season: 1, number: 2, name: "The End of the World (1)"),
                       EpisodeInfo(id: 3, season: 1, number: 3, name: "The End of the World (2)")]
        let titlesDE = [1: "Rose", 2: "Das Ende der Welt (1)", 3: "Das Ende der Welt (2)"]
        // The rip flow: German file gets the German title; an older English file has the English one.
        let ripDE = builder.episodeName(series: show, episode: EpisodeInfo(id: 2, season: 1, number: 2, name: "Das Ende der Welt (1)"),
                                        second: airedEN[2], quality: Quality(Self.info))
        let oldEN = builder.episodeName(series: show, episode: airedEN[0], quality: Quality(english))
        let folder = "Doctor Who (2005) [tvdbid-78804]/Season 1"
        makeFile("\(folder)/\(ripDE).mkv")
        makeFile("\(folder)/\(oldEN).mkv")
        let found = LibrarySeriesRenamer.discover(root: root)
        var (series, entries) = recognized(found, seasons: [1: airedEN])
        series[0].titles = ["eng": Dictionary(uniqueKeysWithValues: airedEN.map { ($0.id, $0.name!) }), "deu": titlesDE]
        entries = entries.map { entry in
            var entry = entry
            if entry.url.lastPathComponent.hasPrefix(oldEN) { entry.info = english }
            return entry
        }
        let planned = LibrarySeriesRenamer.plan(series: series, entries: entries, builder: builder)
        #expect(planned.allSatisfy { $0.status == .unchanged },
                "\(planned.filter { $0.status != .unchanged }.map { ($0.url.lastPathComponent, $0.newName ?? "-") })")
    }

    /// A title language chosen for the series (Doctor Who in English) wins over the German audio of the file.
    @Test func chosenTitleLanguageWinsOverAudio() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let show = SeriesCandidate(id: 78804, name: "Doctor Who", year: 2005)
        let airedEN = [EpisodeInfo(id: 1, season: 1, number: 1, name: "Rose"),
                       EpisodeInfo(id: 2, season: 1, number: 2, name: "The End of the World")]
        let titlesDE = [1: "Rose", 2: "Das Ende der Welt"]
        let ripDE = builder.episodeName(series: show, episode: EpisodeInfo(id: 2, season: 1, number: 2, name: "Das Ende der Welt"),
                                        quality: Quality(Self.info))
        let wanted = builder.episodeName(series: show, episode: airedEN[1], quality: Quality(Self.info))
        makeFile("Doctor Who (2005) [tvdbid-78804]/Season 1/\(ripDE).mkv")
        let found = LibrarySeriesRenamer.discover(root: root)
        var (series, entries) = recognized(found, seasons: [1: airedEN])
        series[0].titles = ["eng": Dictionary(uniqueKeysWithValues: airedEN.map { ($0.id, $0.name!) }), "deu": titlesDE]
        let automatic = LibrarySeriesRenamer.plan(series: series, entries: entries, builder: builder)
        #expect(automatic.filter { $0.kind == .episode }.allSatisfy { $0.status == .unchanged })
        series[0].titleLanguage = "eng"
        entries = LibrarySeriesRenamer.plan(series: series, entries: entries, builder: builder)
        let episode = try #require(entries.first { $0.kind == .episode })
        #expect(episode.newName == wanted + ".mkv")
        #expect(wanted.contains("The.End.of.the.World") && wanted.contains("German"))
    }

    @Test func retitledKeepsEpisodesAndSwapsNames() {
        let german = [EpisodeInfo(id: 1, season: 1, number: 1, name: "Rose"),
                      EpisodeInfo(id: 2, season: 1, number: 2, name: "Das Ende der Welt", runtime: 45)]
        let english = [EpisodeInfo(id: 2, season: 1, number: 2, name: "The End of the World")]
        let result = SeriesMatcher.retitled(german, with: english)
        #expect(result.map(\.name) == ["Rose", "The End of the World"])
        #expect(result[1].runtime == 45 && result.map(\.id) == [1, 2])
        #expect(SeriesMatcher.language(for: nil, chosen: "deu") == "deu")
        #expect(SeriesMatcher.language(for: nil, chosen: nil) == "eng")
    }

    /// Regression: a rip sorted into "Doctor Who (2005)/Staffel 1" renames the folders on the way in;
    /// Rename Library then finds nothing to change.
    @Test func ripIntoOldFoldersLeavesNothingForRenameLibrary() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let show = SeriesCandidate(id: 78804, name: "Doctor Who", year: 2005)
        let rose = EpisodeInfo(id: 1, season: 1, number: 1, name: "Rose")
        let inbox = makeFile("Inbox/t00.mkv")
        makeFile("Series/Doctor Who (2005)/Staffel 1/keep.txt")
        let library = root.appendingPathComponent("Series")
        let name = builder.episodeName(series: show, episode: rose, quality: Quality(Self.info))
        let placement = LibraryPlacer(seriesRoots: [library], movieRoot: nil)
            .placeEpisode(file: inbox, name: name, series: show.name, year: show.year, tvdbID: show.id, season: 1)
        #expect(placement.problem == nil && placement.folderRenames.count == 2)
        _ = try Renamer(journalFolder: root.appendingPathComponent("Journal"))
            .apply(placement.folderRenames + placement.operations)
        let found = LibrarySeriesRenamer.discover(root: library, protected: [library])
        let (series, entries) = recognized(found, seasons: [1: [rose]])
        let planned = LibrarySeriesRenamer.plan(series: series, entries: entries, builder: builder)
        #expect(!planned.isEmpty && planned.allSatisfy { $0.status == .unchanged },
                "\(planned.filter { $0.status != .unchanged }.map { ($0.url.lastPathComponent, $0.newName ?? "-") })")
    }

    @Test func caseOnlySeasonFolder() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        makeFile("Show (2005) [tvdbid-1]/season 1/Show.2005.S01E01.A.\(Self.quality)-boe.mkv")
        let (series, entries) = recognized(LibrarySeriesRenamer.discover(root: root), id: 1, name: "Show",
                                           seasons: [1: episodes(1, ["A"])])
        let planned = LibrarySeriesRenamer.plan(series: series, entries: entries, builder: builder)
        #expect(planned.first { $0.kind == .season }?.status == .rename)
        #expect(planned.filter { $0.kind != .season }.allSatisfy { $0.status == .unchanged })
        let journal = try renamer.apply(LibrarySeriesRenamer.operations(planned))
        #expect(names(in: "Show (2005) [tvdbid-1]") == ["Season 1"])
        try renamer.undo(journal)
        #expect(names(in: "Show (2005) [tvdbid-1]") == ["season 1"])
    }
}
