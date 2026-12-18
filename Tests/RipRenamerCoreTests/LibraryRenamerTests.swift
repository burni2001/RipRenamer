import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct MovieNameParserTests {
    @Test func ownSceneName() {
        let p = MovieNameParser.parse("The.Matrix.1999.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe")
        #expect(p == ParsedMovieName(title: "The Matrix", year: 1999, source: "BluRay", remux: true, group: "boe"))
    }

    @Test func foreignSceneName() {
        let p = MovieNameParser.parse("The.Matrix.1999.German.DL.1080p.BluRay.x264-SPARKS")
        #expect(p == ParsedMovieName(title: "The Matrix", year: 1999, source: "BluRay", encoded: true, group: "SPARKS"))
    }

    @Test func codecDashesAreNoGroup() {
        #expect(MovieNameParser.parse("2001.A.Space.Odyssey.1968.German.DL.1080p.BluRay.AVC.DTS-HD.MA.5.1")
                == ParsedMovieName(title: "2001 A Space Odyssey", year: 1968, source: "BluRay"))
        #expect(MovieNameParser.parse("Movie.2010.German.DL.720p.WEB-DL")
                == ParsedMovieName(title: "Movie", year: 2010, source: "WEB-DL"))
        #expect(MovieNameParser.parse("Heat.1995.German.DL.1080p.BluRay.x264-X").group == nil)
    }

    @Test func mediaCenterNames() {
        #expect(MovieNameParser.parse("The Matrix (1999)") == ParsedMovieName(title: "The Matrix", year: 1999))
        #expect(MovieNameParser.parse("The Matrix (1999) [tmdbid-603]")
                == ParsedMovieName(title: "The Matrix", year: 1999, tmdbID: 603))
        #expect(MovieNameParser.parse("Amélie (2001) {tmdb-194}").tmdbID == 194)
        #expect(MovieNameParser.parse("Heat (1995) [imdbid-tt0113277]") == ParsedMovieName(title: "Heat", year: 1995))
        #expect(MovieNameParser.parse("Blade Runner 2049 (2017)").title == "Blade Runner 2049")
        #expect(MovieNameParser.parse("Movie Without Year").title == "Movie Without Year")
    }

    @Test func titlesThatLookLikeYears() {
        let a = MovieNameParser.parse("1917.2019.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.7.1-boe")
        #expect(a.title == "1917" && a.year == 2019)
        let b = MovieNameParser.parse("2012.2009.German.DL.1080p.BluRay.x264-DETAiLS")
        #expect(b.title == "2012" && b.year == 2009 && b.group == "DETAiLS")
        let c = MovieNameParser.parse("Blade.Runner.2049.2017.German.DL.2160p.UHD.BluRay.HEVC-boe")
        #expect(c.title == "Blade Runner 2049" && c.year == 2017 && c.source == "UHD.BluRay")
        let d = MovieNameParser.parse("Wonder.Woman.1984.2020.German.DL.2160p.UHD.BluRay.REMUX.HEVC-boe")
        #expect(d.title == "Wonder Woman 1984" && d.year == 2020 && d.remux)
        let e = MovieNameParser.parse("The.German.2006.German.DL.1080p.BluRay.x264-iNTENSO")
        #expect(e.title == "The German" && e.year == 2006)
    }

    @Test func editions() {
        #expect(MovieNameParser.parse("Rambo.2008.Extended.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe").edition
                == "Extended")
        let boot = MovieNameParser.parse("Das.Boot.1981.Directors.Cut.German.576p.DVD.REMUX.MPEG2.AC3.5.1-BOE")
        #expect(boot == ParsedMovieName(title: "Das Boot", year: 1981, edition: "Directors.Cut", source: "DVD",
                                        remux: true, group: "BOE"))
        #expect(MovieNameParser.parse("Alien (1979) {edition-Director's Cut}").edition == "Directors.Cut")
        #expect(MovieNameParser.parse("Aliens (1986) - Extended").edition == "Extended")
        // Edition words in the title are no edition.
        #expect(MovieNameParser.parse("Uncut.Gems.2019.German.DL.1080p.WEB.H264-ZeroTwo")
                == ParsedMovieName(title: "Uncut Gems", year: 2019, source: "WEB", group: "ZeroTwo"))
        #expect(MovieNameParser.parse("The.Final.Cut.2004.German.1080p.BluRay.x264-DETAiLS").edition == nil)
        #expect(MovieNameParser.parse("DC.League.of.Super-Pets.2022.German.1080p.WEB.H264-LDJD").edition == nil)
    }

    @Test func sources() {
        #expect(MovieNameParser.parse("Heat.1995.German.DL.2160p.UHD.BluRay.REMUX.HEVC-boe").source == "UHD.BluRay")
        #expect(MovieNameParser.parse("Heat.1995.German.DVDRip.XviD-GRP").source == "DVD")
        #expect(MovieNameParser.parse("Heat.1995.German.1080p.WEBRip.x264-GRP").source == "WEBRip")
        #expect(MovieNameParser.parse("Heat.1995.German.720p.HDTV.x264-GRP").source == "HDTV")
        #expect(MovieNameParser.parse("Heat (1995)").source == nil)
    }

    @Test func folderFillsGaps() {
        let p = MovieNameParser.parse(file: "movie", folder: "The Matrix (1999) [tmdbid-603]")
        #expect(p == ParsedMovieName(title: "The Matrix", year: 1999, tmdbID: 603))
        let q = MovieNameParser.parse(file: "The.Matrix.1999.German.DL.1080p.BluRay.x264-SPARKS",
                                      folder: "The Matrix (1999) [tmdbid-603]")
        #expect(q == ParsedMovieName(title: "The Matrix", year: 1999, tmdbID: 603, source: "BluRay", encoded: true, group: "SPARKS"))
    }
}

@Suite struct LibraryRenamerTests {
    let root: URL
    let renamer: Renamer
    let builder = SceneNameBuilder()

    static let fullHD = MediaInfo(duration: 136 * 60,
                                  video: [VideoTrack(codec: "h264", width: 1920, height: 1080)],
                                  audio: [AudioTrack(codec: "dts", profile: "DTS-HD MA", channels: 6, language: "ger"),
                                          AudioTrack(codec: "dts", profile: "DTS-HD MA", channels: 6, language: "eng")])
    static let dvd = MediaInfo(duration: 136 * 60,
                               video: [VideoTrack(codec: "mpeg2video", width: 720, height: 576)],
                               audio: [AudioTrack(codec: "ac3", channels: 6, language: "ger")])
    static let matrix = MovieCandidate(id: 603, title: "Matrix", year: 1999, runtime: 136, score: 1)
    static let fullName = "Matrix.1999.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1"

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryRenamerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        renamer = Renamer(journalFolder: root.appendingPathComponent(".journal"))
    }

    @discardableResult
    func makeFile(_ path: String, size: Int = 10) -> URL {
        let url = root.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 1, count: size))
        return url
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }

    /// Names on disk with their real case (fileExists ignores case on APFS).
    func names(in path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(path).path)) ?? []).sorted()
    }

    func recognized(_ movie: LibraryMovie, info: MediaInfo = LibraryRenamerTests.fullHD,
                    candidate: MovieCandidate = LibraryRenamerTests.matrix) -> LibraryMovie {
        var movie = movie
        movie.info = info
        movie.candidates = [candidate]
        movie.selectedID = candidate.id
        movie.confidence = candidate.score
        return movie
    }

    var volumeIsCaseInsensitive: Bool {
        let probe = makeFile("CaseProbe.txt")
        defer { try? FileManager.default.removeItem(at: probe) }
        return FileManager.default.fileExists(atPath: root.appendingPathComponent("caseprobe.TXT").path)
    }

    // MARK: Finding

    @Test func discoversMovieFoldersExtrasAndLooseFiles() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        makeFile("The Matrix (1999)/The Matrix (1999).mkv", size: 1000)
        makeFile("The Matrix (1999)/The Matrix (1999)-trailer.mkv", size: 900)
        makeFile("The Matrix (1999)/Extras/Making of.mkv", size: 2000)
        makeFile("Collection/Heat (1995)/Heat.1995.German.DL.1080p.BluRay.x264-SPARKS.mkv", size: 500)
        makeFile("Two Parts (2000)/cd1.mkv", size: 500)
        makeFile("Two Parts (2000)/cd2.mkv", size: 450)
        makeFile("Loose.Movie.2005.German.1080p.BluRay.x264-GRP.mkv", size: 100)
        makeFile("Empty/readme.txt")

        let movies = LibraryRenamer.discover(root: root)
        #expect(movies.count == 4)
        let matrix = try #require(movies.first { $0.parsed.title == "The Matrix" })
        #expect(matrix.video.lastPathComponent == "The Matrix (1999).mkv")
        #expect(!matrix.multipleVideos)
        let heat = try #require(movies.first { $0.parsed.title == "Heat" })
        #expect(heat.folder?.lastPathComponent == "Heat (1995)")
        #expect(movies.first { $0.folder?.lastPathComponent == "Two Parts (2000)" }?.multipleVideos == true)
        let loose = try #require(movies.first { $0.parsed.title == "Loose Movie" })
        #expect(loose.folder == nil)
    }

    @Test func singleMovieFolderIsItsOwnRoot() {
        defer { try? FileManager.default.removeItem(at: root) }
        makeFile("The Matrix (1999).mkv")
        let movies = LibraryRenamer.discover(root: root)
        #expect(movies.count == 1)
        #expect(movies.first?.folder?.standardizedFileURL == root.standardizedFileURL)
    }

    @Test func flatFolderOfVideosHoldsLooseFiles() {
        defer { try? FileManager.default.removeItem(at: root) }
        makeFile("Big.Movie.2001.mkv", size: 1000)
        makeFile("Small.Movie.2002.mkv", size: 100)
        makeFile("Other.Movie.2003.mkv", size: 90)
        let movies = LibraryRenamer.discover(root: root)
        #expect(movies.count == 3)
        #expect(movies.allSatisfy { $0.folder == nil && !$0.multipleVideos })
        let planned = LibraryRenamer.plan(movies.map { recognized($0) }, builder: builder)
        #expect(planned.allSatisfy { $0.folderOperation == nil })
        #expect(planned.flatMap(\.operations).allSatisfy { !Renamer.isDirectory($0.source, fileManager: .default) })
    }

    // MARK: Recognition

    @Test func recognizesByTMDBIDOrSearch() async throws {
        let database = FakeMovieDatabase(
            searchResults: ["Heat|1995": [MovieSearchResult(id: 949, title: "Heat", releaseDate: "1995-12-15")]],
            details: [603: MovieDetails(id: 603, title: "Matrix", releaseDate: "1999-03-31", runtime: 136),
                      949: MovieDetails(id: 949, title: "Heat", releaseDate: "1995-12-15", runtime: 170)])
        let probe: LibraryRenamer.Probe = { _ in LibraryRenamerTests.fullHD }
        let byID = try await LibraryRenamer.recognize(
            LibraryMovie(video: URL(fileURLWithPath: "/x/movie.mkv"), folder: nil,
                         parsed: ParsedMovieName(title: "The Matrix", year: 1999, tmdbID: 603)),
            probe: probe, database: database)
        #expect(byID.selectedID == 603 && byID.confidence == 1 && byID.notes.isEmpty)

        let bySearch = try await LibraryRenamer.recognize(
            LibraryMovie(video: URL(fileURLWithPath: "/x/heat.mkv"), folder: nil,
                         parsed: ParsedMovieName(title: "Heat", year: 1995)),
            probe: { _ in MediaInfo(duration: 170 * 60) }, database: database)
        #expect(bySearch.selectedID == 949)
        #expect(bySearch.confidence >= Classifier.askThreshold)

        let unknown = try await LibraryRenamer.recognize(
            LibraryMovie(video: URL(fileURLWithPath: "/x/x.mkv"), folder: nil, parsed: ParsedMovieName(title: "Nothing")),
            probe: probe, database: database)
        #expect(unknown.selectedID == nil && !unknown.notes.isEmpty)
    }

    // MARK: Planning

    @Test func planRenamesFileSidecarsAndFolder() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let video = makeFile("The Matrix (1999)/The Matrix (1999).mkv")
        makeFile("The Matrix (1999)/The Matrix (1999).de.srt")
        makeFile("The Matrix (1999)/The Matrix (1999)-thumb.jpg")
        makeFile("The Matrix (1999)/poster.jpg")
        var movie = LibraryMovie(video: video, folder: video.deletingLastPathComponent(),
                                 parsed: MovieNameParser.parse(file: "The Matrix (1999)", folder: "The Matrix (1999)"))
        movie = recognized(movie)
        let planned = LibraryRenamer.plan([movie], builder: builder)[0]
        // No source in the old name: assumed from the resolution, so the row needs a look.
        #expect(planned.status == .check)
        #expect(planned.newFileName == Self.fullName + "-boe.mkv")
        #expect(planned.newFolderName == Self.fullName + "-boe [tmdbid-603]")
        #expect(planned.operations.count == 4)
        #expect(planned.operations.last?.source.lastPathComponent == "The Matrix (1999)")
        #expect(!planned.willRename)
    }

    @Test func groupTagRule() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        func plannedName(_ file: String, tag: String = "boe", tagOn: Bool = true) -> String? {
            let video = makeFile("\(file)/\(file).mkv")
            var options = SceneNameOptions()
            options.releaseTag = tagOn
            let movie = recognized(LibraryMovie(video: video, folder: video.deletingLastPathComponent(),
                                                parsed: MovieNameParser.parse(file: file, folder: file)))
            return LibraryRenamer.plan([movie], builder: SceneNameBuilder(tag: tag, options: options))[0].newFileName
        }
        // Someone else's tag stays, even when tags are turned off.
        #expect(plannedName("The.Matrix.1999.German.DL.1080p.BluRay.x264-SPARKS")
                == "Matrix.1999.German.DL.1080p.BluRay.AVC.DTS-HD.MA.5.1-SPARKS.mkv")
        #expect(plannedName("Heat.1999.German.DL.1080p.BluRay.x264-SPARKS", tagOn: false)?.hasSuffix("-SPARKS.mkv") == true)
        // -boe/-BOE and no tag get the tag from Settings.
        #expect(plannedName("The.Matrix.1999.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-BOE", tag: "xyz")
                == Self.fullName + "-xyz.mkv")
        #expect(plannedName("Matrix.1999.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1")
                == Self.fullName + "-boe.mkv")
    }

    /// Regression: a movie named and placed by the rip flow stays unchanged.
    @Test func ripNamedMovieStaysUnchanged() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for (edition, info) in [(nil, Self.fullHD), ("Directors.Cut", Self.dvd)] as [(String?, MediaInfo)] {
            let name = builder.movieName(title: Self.matrix.title, year: Self.matrix.year, edition: edition, quality: Quality(info))
            let folder = builder.movieFolder(name: name, tmdbID: Self.matrix.id)
            let video = makeFile("\(folder)/\(name).mkv")
            let movie = recognized(LibraryMovie(video: video, folder: video.deletingLastPathComponent(),
                                                parsed: MovieNameParser.parse(file: name, folder: folder)), info: info)
            let planned = LibraryRenamer.plan([movie], builder: builder)[0]
            #expect(planned.status == .unchanged, "\(name) → \(planned.newFileName ?? "-")")
        }
    }

    @Test func ownCorrectNameIsUnchanged() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let name = Self.fullName + "-boe"
        let video = makeFile("\(name) [tmdbid-603]/\(name).mkv")
        let movie = recognized(LibraryMovie(video: video, folder: video.deletingLastPathComponent(),
                                            parsed: MovieNameParser.parse(file: name, folder: name + " [tmdbid-603]")))
        let planned = LibraryRenamer.plan([movie], builder: builder)[0]
        #expect(planned.status == .unchanged)
        #expect(planned.operations.isEmpty)
    }

    @Test func sureRenameIsPreselectedWeakMatchIsNot() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = "The.Matrix.1999.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe"
        let video = makeFile("\(old)/\(old).mkv")
        let movie = recognized(LibraryMovie(video: video, folder: video.deletingLastPathComponent(),
                                            parsed: MovieNameParser.parse(file: old, folder: old)))
        let sure = LibraryRenamer.plan([movie], builder: builder)[0]
        #expect(sure.status == .rename && sure.willRename)

        var weak = movie
        weak.confidence = 0.5
        let planned = LibraryRenamer.plan([weak], builder: builder)[0]
        #expect(planned.status == .check && !planned.willRename)
        weak.include = true
        #expect(LibraryRenamer.plan([weak], builder: builder)[0].willRename)
    }

    @Test func conflictsBlockOnlyTheirRow() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let a = makeFile("A/The.Matrix.1999.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe.mkv")
        let b = makeFile("B/The.Matrix.1999.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-BOE.mkv")
        let c = makeFile("C/Heat.1995.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe.mkv")
        // D's target folder exists already.
        let d = makeFile("D/Heat.1995.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-xyz.mkv")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Heat.1995.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-xyz [tmdbid-949]"),
                                                withIntermediateDirectories: true)
        let heat = MovieCandidate(id: 949, title: "Heat", year: 1995, score: 1)
        let movies = [recognized(LibraryMovie(video: a, folder: a.deletingLastPathComponent(), parsed: MovieNameParser.parse(file: a.deletingPathExtension().lastPathComponent, folder: "A"))),
                      recognized(LibraryMovie(video: b, folder: b.deletingLastPathComponent(), parsed: MovieNameParser.parse(file: b.deletingPathExtension().lastPathComponent, folder: "B"))),
                      recognized(LibraryMovie(video: c, folder: c.deletingLastPathComponent(), parsed: MovieNameParser.parse(file: c.deletingPathExtension().lastPathComponent, folder: "C")), candidate: heat),
                      recognized(LibraryMovie(video: d, folder: d.deletingLastPathComponent(), parsed: MovieNameParser.parse(file: d.deletingPathExtension().lastPathComponent, folder: "D")), candidate: heat)]
        let planned = LibraryRenamer.plan(movies, builder: builder)
        #expect(planned[0].status == .conflict && planned[1].status == .conflict) // same target
        #expect(planned[2].status == .rename)
        #expect(planned[3].status == .conflict) // target exists
        let operations = LibraryRenamer.operations(planned)
        #expect(operations.count == 1) // C only needs its folder renamed
        try renamer.apply(operations)
        #expect(exists("Heat.1995.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe [tmdbid-949]/Heat.1995.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe.mkv"))
    }

    // MARK: Renaming

    @Test func folderRenameAndUndo() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let video = makeFile("The Matrix (1999)/The.Matrix.1999.German.DL.1080p.BluRay.x264-SPARKS.mkv")
        makeFile("The Matrix (1999)/The.Matrix.1999.German.DL.1080p.BluRay.x264-SPARKS.nfo")
        makeFile("The Matrix (1999)/Extras/Making of.mkv")
        let movie = recognized(LibraryMovie(video: video, folder: video.deletingLastPathComponent(),
                                            parsed: MovieNameParser.parse(file: video.deletingPathExtension().lastPathComponent,
                                                                          folder: "The Matrix (1999)")))
        let planned = LibraryRenamer.plan([movie], builder: builder)[0]
        #expect(planned.status == .rename)
        let journal = try renamer.apply(LibraryRenamer.operations([planned]))
        let folder = "Matrix.1999.German.DL.1080p.BluRay.AVC.DTS-HD.MA.5.1-SPARKS [tmdbid-603]"
        #expect(names(in: "") .contains(folder))
        #expect(!exists("The Matrix (1999)"))
        #expect(names(in: folder) == ["Extras", "Matrix.1999.German.DL.1080p.BluRay.AVC.DTS-HD.MA.5.1-SPARKS.mkv",
                                      "Matrix.1999.German.DL.1080p.BluRay.AVC.DTS-HD.MA.5.1-SPARKS.nfo"])

        try renamer.undo(journal)
        #expect(names(in: "The Matrix (1999)") == ["Extras", "The.Matrix.1999.German.DL.1080p.BluRay.x264-SPARKS.mkv",
                                                   "The.Matrix.1999.German.DL.1080p.BluRay.x264-SPARKS.nfo"])
        #expect(!exists(folder))
    }

    @Test func caseOnlyRenameAndUndo() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        guard volumeIsCaseInsensitive else { return }
        let old = Self.fullName.lowercased() + "-boe"
        let video = makeFile("\(old) [tmdbid-603]/\(old).mkv")
        let movie = recognized(LibraryMovie(video: video, folder: video.deletingLastPathComponent(),
                                            parsed: MovieNameParser.parse(file: old, folder: old + " [tmdbid-603]")))
        let planned = LibraryRenamer.plan([movie], builder: builder)[0]
        #expect(planned.status == .rename)
        #expect(planned.operations.count == 2)
        #expect(Renamer.validate(planned.operations).isEmpty)

        let journal = try renamer.apply(planned.operations)
        let name = Self.fullName + "-boe"
        #expect(names(in: "").contains("\(name) [tmdbid-603]"))
        #expect(names(in: "\(name) [tmdbid-603]") == ["\(name).mkv"])

        try renamer.undo(journal)
        #expect(names(in: "").contains("\(old) [tmdbid-603]"))
        #expect(names(in: "\(old) [tmdbid-603]") == ["\(old).mkv"])
    }

    @Test func thumbnailMovesWithTheVideo() {
        defer { try? FileManager.default.removeItem(at: root) }
        let video = makeFile("Old.mkv")
        makeFile("Old-thumb.jpg")
        makeFile("Old.jpg")
        makeFile("Older-thumb.jpg")
        let operations = FilePlanner.operations(for: video, name: "New", in: root)
        #expect(Set(operations.map(\.destination.lastPathComponent)) == ["New.mkv", "New-thumb.jpg", "New.jpg"])
    }

    @Test func sourceAndEditionByHand() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let video = makeFile("Death Proof (2007)/Death Proof (2007).mkv")
        var movie = recognized(LibraryMovie(video: video, folder: video.deletingLastPathComponent(),
                                            parsed: MovieNameParser.parse(file: "Death Proof (2007)", folder: "Death Proof (2007)")),
                               candidate: MovieCandidate(id: 1991, title: "Death Proof", year: 2007, score: 1))
        // Guessed source: check, not preselected.
        #expect(LibraryRenamer.plan([movie], builder: builder)[0].status == .check)

        movie.sourceOverride = "HD.DVD"
        movie.remuxOverride = false
        movie.editionOverride = SceneNameBuilder.sceneTitle("Grindhouse, 35mm Scan")
        let planned = LibraryRenamer.plan([movie], builder: builder)[0]
        #expect(planned.newFileName == "Death.Proof.2007.Grindhouse.35mm.Scan.German.DL.1080p.HD.DVD.AVC.DTS-HD.MA.5.1-boe.mkv")
        #expect(planned.status == .rename && planned.willRename)

        // Special characters become scene words; "" removes the edition.
        #expect(SceneNameBuilder.sceneTitle("Director's Cut & Uncut / Rémastered") == "Directors.Cut.and.Uncut.Remastered")
        movie.editionOverride = ""
        #expect(LibraryRenamer.plan([movie], builder: builder)[0].newFileName
                == "Death.Proof.2007.German.DL.1080p.HD.DVD.AVC.DTS-HD.MA.5.1-boe.mkv")
        // Only REMUX set by hand: the source is still guessed.
        movie.sourceOverride = nil
        movie.remuxOverride = false
        let guessed = LibraryRenamer.plan([movie], builder: builder)[0]
        #expect(guessed.newFileName == "Death.Proof.2007.German.DL.1080p.BluRay.AVC.DTS-HD.MA.5.1-boe.mkv")
        #expect(guessed.status == .check)
        // Source "None": source and REMUX left out, nothing guessed, noted as set by hand.
        movie.sourceOverride = ""
        movie.remuxOverride = nil
        let noSource = LibraryRenamer.plan([movie], builder: builder)[0]
        #expect(noSource.newFileName == "Death.Proof.2007.German.DL.1080p.AVC.DTS-HD.MA.5.1-boe.mkv")
        #expect(noSource.status == .rename)
        #expect(LibraryRenamer.report([noSource], root: nil).contains("set by hand: no source"))
    }

    /// Own untouched disc rips get REMUX like the rip flow's names; encodes and other groups keep their name.
    @Test func ownDiscRipsAreRemux() {
        let builder = SceneNameBuilder()
        func remux(_ name: String) -> Bool {
            let p = MovieNameParser.parse(name)
            return MovieNameParser.remux(override: nil, source: p.source, parsed: p.remux, encoded: p.encoded,
                                         group: p.group, builder: builder)
        }
        #expect(remux("Scrubs.S01E01.German.576p.DVD.MPEG2.AC3.2.0-boe"))
        #expect(remux("Scrubs.2001.German.576p.DVD.MPEG2.AC3.2.0"))
        #expect(!remux("Movie.2010.720p.BluRay.x264-GRP"))
        #expect(!remux("Movie.2010.1080p.BluRay.AVC-GRP"))
        #expect(!remux("Movie.2021.UHD.2160p.WEB-DL"))
        #expect(!remux("Scrubs.2001.German.DVDRip.XviD-boe"))
        #expect(remux("Movie.2010.1080p.BluRay.REMUX.AVC-GRP"))
    }

    @Test func ownEditionsAndSourcesAreReadBack() {
        let a = MovieNameParser.parse("Death.Proof.2007.Grindhouse.35mm.Scan.German.DL.1080p.HD.DVD.AVC.DTS-HD.MA.5.1-boe")
        #expect(a == ParsedMovieName(title: "Death Proof", year: 2007, edition: "Grindhouse.35mm.Scan", source: "HD.DVD", group: "boe"))
        #expect(MovieNameParser.parse("Star.Wars.1977.German.576p.LaserDisc.MPEG2-boe").source == "LaserDisc")
        #expect(MovieNameParser.parse("Movie.1985.German.VHS.MPEG2-boe").source == "VHS")
        #expect(MovieNameParser.parse("Movie.1985.Special.Edition.German.1080p.BluRay.REMUX-boe").edition == "Special.Edition")
    }

    @Test func reportListsRows() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let video = makeFile("The Matrix (1999)/The Matrix (1999).mkv")
        let movie = recognized(LibraryMovie(video: video, folder: video.deletingLastPathComponent(),
                                            parsed: MovieNameParser.parse(file: "The Matrix (1999)", folder: "The Matrix (1999)")))
        let text = LibraryRenamer.report(LibraryRenamer.plan([movie], builder: builder), root: root)
        #expect(text.contains("CHECK: The Matrix (1999)/The Matrix (1999).mkv"))
        #expect(text.contains("folder: The Matrix (1999) → " + Self.fullName + "-boe [tmdbid-603]"))
    }
}
