import Testing
import Foundation
@testable import RipRenamerCore

@Suite struct LibraryPlacerTests {
    private func temp() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("placer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Real path: the temp folder is a symlink (/var → /private/var), and listings return the real one.
        let real = realpath(dir.path, nil).map { String(cString: $0) } ?? dir.path
        return URL(fileURLWithPath: real)
    }

    private func mkdir(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func touch(_ url: URL, _ text: String = "x") throws {
        try mkdir(url.deletingLastPathComponent())
        try Data(text.utf8).write(to: url)
    }

    @Test func normalizesNames() {
        #expect(LibraryNames.normalize("Marvel's Agents of S.H.I.E.L.D. (2013)") == "marvels agents of s h i e l d")
        #expect(LibraryNames.normalize("Tom & Jerry") == LibraryNames.normalize("Tom and Jerry"))
        #expect(LibraryNames.normalize("Pokémon [tvdbid-1234]") == "pokemon")
        #expect(LibraryNames.normalize("Die Ärzte") == "die arzte")
    }

    @Test func findsExistingSeriesAcrossRoots() throws {
        let a = try temp(), b = try temp()
        try mkdir(a.appendingPathComponent("Futurama [tvdbid-73871]"))
        try mkdir(b.appendingPathComponent("Doctor Who (2005)"))
        let placer = LibraryPlacer(seriesRoots: [a, b], movieRoot: nil)
        #expect(placer.seriesFolder(name: "futurama", year: 1999, tvdbID: 73871) == .existing(URL(fileURLWithPath: a.appendingPathComponent("Futurama [tvdbid-73871]").path)))
        #expect(placer.seriesFolder(name: "Doctor Who", year: 2005, tvdbID: nil) == .existing(URL(fileURLWithPath: b.appendingPathComponent("Doctor Who (2005)").path)))
    }

    @Test func yearDecidesBetweenSameNames() throws {
        let a = try temp()
        try mkdir(a.appendingPathComponent("Doctor Who (2005)"))
        try mkdir(a.appendingPathComponent("Doctor Who (2023)"))
        let placer = LibraryPlacer(seriesRoots: [a], movieRoot: nil)
        #expect(placer.seriesFolder(name: "Doctor Who", year: 2023, tvdbID: nil) == .existing(URL(fileURLWithPath: a.appendingPathComponent("Doctor Who (2023)").path)))
        if case .ambiguous = placer.seriesFolder(name: "Doctor Who", year: nil, tvdbID: nil) {} else { Issue.record("expected ambiguous") }
    }

    @Test func differentYearMakesNewSeries() throws {
        let a = try temp()
        try mkdir(a.appendingPathComponent("Doctor Who (2005)"))
        let placer = LibraryPlacer(seriesRoots: [a], movieRoot: nil)
        #expect(placer.seriesFolder(name: "Doctor Who", year: 2023, tvdbID: nil) == .new(a.appendingPathComponent("Doctor Who (2023)")))
    }

    @Test func keepsSeasonSpelling() throws {
        let a = try temp()
        let series = a.appendingPathComponent("Show (2000)")
        try mkdir(series.appendingPathComponent("Staffel 01"))
        try mkdir(series.appendingPathComponent("Staffel 02"))
        let placer = LibraryPlacer(seriesRoots: [a], movieRoot: nil)
        #expect(placer.seasonFolderName(in: series, season: 2) == "Staffel 02")
        #expect(placer.seasonFolderName(in: series, season: 3) == "Staffel 03")
        #expect(placer.seasonFolderName(in: series, season: 0) == "Specials")
        try mkdir(series.appendingPathComponent("specials"))
        #expect(placer.seasonFolderName(in: series, season: 0) == "specials")
    }

    @Test func unpaddedSeasonsStayUnpadded() throws {
        let a = try temp()
        let series = a.appendingPathComponent("Show")
        try mkdir(series.appendingPathComponent("Season 1"))
        let placer = LibraryPlacer(seriesRoots: [a], movieRoot: nil)
        #expect(placer.seasonFolderName(in: series, season: 4) == "Season 4")
    }

    /// An existing "Doctor Who (2005)/Staffel 1" is renamed in the same run, never doubled; afterwards
    /// Rename Library has nothing left to change.
    @Test func existingFoldersGetTheLibraryScheme() throws {
        let a = try temp(), inbox = try temp()
        let series = a.appendingPathComponent("Doctor Who (2005)")
        try mkdir(series.appendingPathComponent("Staffel 1"))
        try touch(series.appendingPathComponent("Staffel 1/Old.S01E01.mkv"))
        let file = inbox.appendingPathComponent("t00.mkv")
        try touch(file)
        let placer = LibraryPlacer(seriesRoots: [a], movieRoot: nil)
        let p = placer.placeEpisode(file: file, name: "Doctor.Who.2005.S01E02", series: "Doctor Who", year: 2005,
                                    tvdbID: 78804, season: 1)
        let renamed = a.appendingPathComponent("Doctor Who (2005) [tvdbid-78804]")
        #expect(p.problem == nil)
        #expect(p.folderRenames.map(\.destination.lastPathComponent) == ["Season 1", "Doctor Who (2005) [tvdbid-78804]"])
        #expect(p.folder.path == renamed.appendingPathComponent("Season 1").path)
        #expect(p.newFolders.isEmpty)
        let operations = p.folderRenames + p.operations
        #expect(Renamer.validate(operations).isEmpty)
        let journalDir = try temp()
        let journal = try Renamer(journalFolder: journalDir).apply(operations)
        #expect(FileManager.default.fileExists(atPath: renamed.appendingPathComponent("Season 1/Doctor.Who.2005.S01E02.mkv").path))
        #expect(FileManager.default.fileExists(atPath: renamed.appendingPathComponent("Season 1/Old.S01E01.mkv").path))
        #expect(!FileManager.default.fileExists(atPath: series.path))
        // Same series again: nothing more to rename.
        let again = LibraryPlacer(seriesRoots: [a], movieRoot: nil)
            .placeEpisode(file: file, name: "x", series: "Doctor Who", year: 2005, tvdbID: 78804, season: 1)
        #expect(again.folderRenames.isEmpty)
        try Renamer(journalFolder: journalDir).undo(journal)
        #expect(FileManager.default.fileExists(atPath: series.appendingPathComponent("Staffel 1/Old.S01E01.mkv").path))
        #expect(FileManager.default.fileExists(atPath: file.path))

        // Both spellings already there: never merged.
        try mkdir(series.appendingPathComponent("Season 2"))
        try mkdir(series.appendingPathComponent("Staffel 2"))
        let both = LibraryPlacer(seriesRoots: [a], movieRoot: nil)
            .placeEpisode(file: file, name: "x", series: "Doctor Who", year: 2005, tvdbID: 78804, season: 2)
        #expect(both.problem == nil && both.folderRenames.map(\.source.lastPathComponent) == ["Doctor Who (2005)"])
        try mkdir(renamed)
        let taken = LibraryPlacer(seriesRoots: [a], movieRoot: nil)
            .placeEpisode(file: file, name: "x", series: "Doctor Who", year: 2005, tvdbID: 78804, season: 1)
        // The folder with the ID wins; the old one is left for Rename Library, nothing is merged.
        #expect(taken.problem == nil && taken.folderRenames.isEmpty && taken.folder.path.hasPrefix(renamed.path + "/"))
    }

    @Test func newSeriesGetsFolderAndSeason() throws {
        let a = try temp(), inbox = try temp()
        let file = inbox.appendingPathComponent("t00.mkv")
        try touch(file)
        let placer = LibraryPlacer(seriesRoots: [a], movieRoot: nil, newSeriesRoot: a)
        let p = placer.placeEpisode(file: file, name: "Show.S01E01", series: "Show", year: 2020, tvdbID: 1, season: 1)
        let target = a.appendingPathComponent("Show (2020) [tvdbid-1]/Season 1")
        #expect(p.folder == target)
        #expect(p.operations.first?.destination == target.appendingPathComponent("Show.S01E01.mkv"))
        #expect(p.newFolders.map(\.lastPathComponent) == ["Show (2020) [tvdbid-1]", "Season 1"])
        #expect(p.problem == nil)
    }

    @Test func moviesGoToOwnFolderWithSidecars() throws {
        let movies = try temp(), inbox = try temp()
        let file = inbox.appendingPathComponent("disc.mkv")
        try touch(file)
        try touch(inbox.appendingPathComponent("disc.de.srt"))
        let placer = LibraryPlacer(seriesRoots: [], movieRoot: movies)
        let p = placer.placeMovie(file: file, name: "Ninja Scroll (1993)", folderName: "Ninja Scroll (1993) [tmdbid-5]")
        let folder = movies.appendingPathComponent("Ninja Scroll (1993) [tmdbid-5]")
        #expect(p.operations.count == 2)
        #expect(p.operations[0].destination == folder.appendingPathComponent("Ninja Scroll (1993).mkv"))
        #expect(p.operations[1].destination == folder.appendingPathComponent("Ninja Scroll (1993).de.srt"))
    }

    @Test func missingMovieRootIsAProblem() throws {
        let inbox = try temp()
        let file = inbox.appendingPathComponent("a.mkv")
        try touch(file)
        let placer = LibraryPlacer(seriesRoots: [], movieRoot: URL(fileURLWithPath: "/Volumes/DoesNotExist-\(UUID().uuidString)/Filme"))
        #expect(placer.placeMovie(file: file, name: "A", folderName: "A").problem != nil)
    }

    @Test func conflictIsReportedAndNeverOverwritten() throws {
        let a = try temp(), inbox = try temp()
        let target = a.appendingPathComponent("Show (2020)/Season 1")
        try touch(target.appendingPathComponent("Show.S01E01.mkv"), "old")
        let file = inbox.appendingPathComponent("t00.mkv")
        try touch(file, "new")
        let placer = LibraryPlacer(seriesRoots: [a], movieRoot: nil)
        let p = placer.placeEpisode(file: file, name: "Show.S01E01", series: "Show", year: 2020, tvdbID: nil, season: 1)
        #expect(Renamer.validate(p.operations).contains(.destinationExists(p.operations[0].destination)))
        #expect(throws: RenameError.self) { try Renamer(journalFolder: inbox.appendingPathComponent("j")).apply(p.operations) }
        #expect(try String(contentsOf: target.appendingPathComponent("Show.S01E01.mkv"), encoding: .utf8) == "old")
    }

    @Test func missingVolumeBlocksWithoutWriting() {
        let op = RenameOperation(source: URL(fileURLWithPath: "/tmp/x.mkv"),
                                 destination: URL(fileURLWithPath: "/Volumes/NoSuchVolume-1234/Serien/x.mkv"))
        #expect(Renamer.validate([op]).contains(.volumeMissing("NoSuchVolume-1234")))
    }

    @Test func moveCreatesFoldersAndUndoRemovesThem() throws {
        let a = try temp(), inbox = try temp(), journal = try temp()
        let file = inbox.appendingPathComponent("t00.mkv")
        try touch(file, "data")
        let placer = LibraryPlacer(seriesRoots: [a], movieRoot: nil, newSeriesRoot: a)
        let p = placer.placeEpisode(file: file, name: "Show.S01E01", series: "Show", year: 2020, tvdbID: nil, season: 1)
        let renamer = Renamer(journalFolder: journal)
        let done = try renamer.apply(p.operations)
        #expect(FileManager.default.fileExists(atPath: p.operations[0].destination.path))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try renamer.undo(done)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: a.appendingPathComponent("Show (2020)").path))
    }

    @Test func safeCopyVerifiesAndRemovesSource() throws {
        let src = try temp(), dst = try temp()
        let file = src.appendingPathComponent("big.mkv")
        try touch(file, String(repeating: "abc", count: 100_000))
        let target = dst.appendingPathComponent("big.mkv")
        var tracker = Renamer.ProgressTracker(total: Renamer.fileSize(file) * 2, report: nil)
        try Renamer.transfer(from: file, to: target, fileManager: .default, forceCopy: true, tracker: &tracker)
        #expect(Renamer.fileSize(target) == 300_000)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: target.path + ".partial"))
        #expect(tracker.done == 600_000)   // copied once, read back once for the checksum
    }
}
