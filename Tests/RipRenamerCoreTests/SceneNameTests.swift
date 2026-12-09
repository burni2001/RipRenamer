import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct SceneNameTests {
    @Test(arguments: [
        ("The Matrix", "The.Matrix"),
        ("Der Tod steht ihr gut", "Der.Tod.steht.ihr.gut"),
        ("Will & Grace", "Will.and.Grace"),
        ("Die fabelhafte Welt der Amélie", "Die.fabelhafte.Welt.der.Amelie"),
        ("Schöne Grüße", "Schoene.Gruesse"),
        ("Spider-Man: No Way Home", "Spider-Man.No.Way.Home"),
        ("Mission: Impossible – Dead Reckoning", "Mission.Impossible.Dead.Reckoning"),
        ("Director's Cut", "Directors.Cut")
    ])
    func sceneTitle(input: String, expected: String) {
        #expect(SceneNameBuilder.sceneTitle(input) == expected)
    }

    @Test func movieNameFromRealRip() throws {
        let quality = Quality(try fixture("nightmare"))
        let name = SceneNameBuilder().movieName(title: "A Nightmare on Elm Street", year: 1984,
                                                edition: nil, quality: quality)
        #expect(name == "A.Nightmare.on.Elm.Street.1984.German.DL.1080p.BluRay.REMUX.VC-1.DTS-HD.MA.7.1-boe")
    }

    @Test func movieNameWithEditionAndUHD() throws {
        let quality = Quality(try fixture("rambo"))
        let name = SceneNameBuilder().movieName(title: "John Rambo", year: 2008,
                                                edition: "Extended", quality: quality)
        #expect(name == "John.Rambo.2008.Extended.2160p.UHD.BluRay.REMUX.HDR10.HEVC.10bit.TrueHD.7.1-boe")
    }

    @Test func movieFolderCarriesTMDBTag() {
        let folder = SceneNameBuilder().movieFolder(name: "The.Matrix.1999-boe", tmdbID: 603)
        #expect(folder == "The.Matrix.1999-boe [tmdbid-603]")
    }

    @Test func untouchedInsteadOfRemux() throws {
        let quality = Quality(try fixture("doctorwho"))
        let name = SceneNameBuilder(remuxToken: "UNTOUCHED").movieName(title: "X", year: nil, edition: "", quality: quality)
        #expect(name == "X.1080p.BluRay.UNTOUCHED.AVC.DTS-HD.MA.5.1-boe")
    }
}

@Suite struct EditionTests {
    @Test(arguments: [
        ("RAMBO_EXTENDED", "Extended"),
        ("Terminator 2 Directors Cut", "Directors.Cut"),
        ("Rambo.2008.THEATRICAL.2160p", "THEATRICAL"),
        ("Doom.2005.Unrated.Extended", "Extended.Unrated"),
        ("THE_MATRIX", nil)
    ])
    func detect(input: String, expected: String?) {
        #expect(Edition.detect(in: input) == expected)
    }

    @Test func stripRemovesEditionWords() {
        #expect(Edition.strip("Rambo Extended Edition") == "Rambo")
        #expect(Edition.strip("Blade Runner Final Cut") == "Blade Runner")
        #expect(Edition.strip("The Matrix") == "The Matrix")
    }
}

@Suite struct ReleaseTagTests {
    @Test func validTagsAreAcceptedWithoutTheDash() {
        #expect(SceneNameBuilder.validTag("boe") == "boe")
        #expect(SceneNameBuilder.validTag("-BOE") == "BOE")
        #expect(SceneNameBuilder.validTag("  Grp2 ") == "Grp2")
    }

    @Test func invalidTagsAreRejected() {
        for raw in ["", "  ", "-", "a b", "a-b", "tag!", "böe", "a.b"] {
            #expect(SceneNameBuilder.validTag(raw) == nil, "\(raw)")
        }
    }

    @Test func customTagEndsTheName() {
        let quality = Quality(resolution: "1080p", source: "BluRay", video: "AVC", audio: nil, language: nil)
        let name = SceneNameBuilder(tag: "XYZ").movieName(title: "X", year: nil, edition: "", quality: quality)
        #expect(name.hasSuffix("-XYZ"))
    }
}

@Suite struct SceneNameOptionsTests {
    private func rambo(_ change: (inout SceneNameOptions) -> Void) throws -> String {
        var options = SceneNameOptions()
        change(&options)
        let quality = Quality(try fixture("rambo"))
        return SceneNameBuilder(options: options).movieName(title: "John Rambo", year: 2008, edition: "Extended", quality: quality)
    }

    @Test func defaultOptionsGiveTheFullSceneName() throws {
        #expect(try rambo { _ in } == "John.Rambo.2008.Extended.2160p.UHD.BluRay.REMUX.HDR10.HEVC.10bit.TrueHD.7.1-boe")
        #expect(SceneNameOptions() == (try JSONDecoder().decode(SceneNameOptions.self, from: JSONEncoder().encode(SceneNameOptions()))))
    }

    @Test func eachPartCanBeLeftOut() throws {
        #expect(try rambo { $0.edition = false } == "John.Rambo.2008.2160p.UHD.BluRay.REMUX.HDR10.HEVC.10bit.TrueHD.7.1-boe")
        #expect(try rambo { $0.resolution = false } == "John.Rambo.2008.Extended.UHD.BluRay.REMUX.HDR10.HEVC.10bit.TrueHD.7.1-boe")
        #expect(try rambo { $0.source = false } == "John.Rambo.2008.Extended.2160p.REMUX.HDR10.HEVC.10bit.TrueHD.7.1-boe")
        #expect(try rambo { $0.remux = false } == "John.Rambo.2008.Extended.2160p.UHD.BluRay.HDR10.HEVC.10bit.TrueHD.7.1-boe")
        #expect(try rambo { $0.hdrAndBitDepth = false } == "John.Rambo.2008.Extended.2160p.UHD.BluRay.REMUX.HEVC.TrueHD.7.1-boe")
        #expect(try rambo { $0.videoCodec = false } == "John.Rambo.2008.Extended.2160p.UHD.BluRay.REMUX.HDR10.10bit.TrueHD.7.1-boe")
        #expect(try rambo { $0.audioCodec = false } == "John.Rambo.2008.Extended.2160p.UHD.BluRay.REMUX.HDR10.HEVC.10bit.7.1-boe")
        #expect(try rambo { $0.audioChannels = false } == "John.Rambo.2008.Extended.2160p.UHD.BluRay.REMUX.HDR10.HEVC.10bit.TrueHD-boe")
        #expect(try rambo { $0.releaseTag = false } == "John.Rambo.2008.Extended.2160p.UHD.BluRay.REMUX.HDR10.HEVC.10bit.TrueHD.7.1")
    }

    @Test func combinationsAndEpisodeTitle() throws {
        #expect(try rambo { $0.remux = false; $0.audioCodec = false; $0.audioChannels = false; $0.releaseTag = false }
                == "John.Rambo.2008.Extended.2160p.UHD.BluRay.HDR10.HEVC.10bit")
        let quality = Quality(resolution: "1080p", source: "BluRay", video: "AVC", audio: "DTS-HD.MA.5.1", language: "German.DL",
                              parts: .init(videoCodec: "AVC", audioCodec: "DTS-HD.MA", audioChannels: "5.1"))
        var options = SceneNameOptions()
        options.episodeTitle = false
        options.language = false
        let name = SceneNameBuilder(options: options).episodeName(series: "Doctor Who", year: 2005, season: 1, episode: 1,
                                                                  title: "Rose", quality: quality)
        #expect(name == "Doctor.Who.2005.S01E01.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe")
    }

    @Test func atmosStaysWithTheCodec() {
        let track = AudioTrack(codec: "truehd", profile: "Dolby TrueHD + Dolby Atmos", channels: 8, language: "eng")
        let pieces = Quality.audioPieces(track)
        #expect(Quality.audioLabel(track) == "TrueHD.7.1.Atmos")
        #expect(pieces.codec == "TrueHD.Atmos" && pieces.channels == "7.1")
    }
}
