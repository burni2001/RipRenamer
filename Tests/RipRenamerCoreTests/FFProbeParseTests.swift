import Foundation
import Testing
@testable import RipRenamerCore

func fixture(_ name: String) throws -> MediaInfo {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try FFProbe.parse(Data(contentsOf: url))
}

@Suite struct FFProbeParseTests {
    @Test func doctorWhoBluRayRip() throws {
        let info = try fixture("doctorwho")
        #expect(info.containerTitle == "Doctor Who Series 4 Disc 1")
        #expect(Int(info.duration) == 4505)
        #expect(info.chapters.count == 13)
        #expect(info.video.first?.width == 1920)
        #expect(info.audio.count == 3)
        #expect(info.audio.first?.profile == "DTS-HD MA")

        let quality = Quality(info)
        #expect(quality.resolution == "1080p")
        #expect(quality.source == "BluRay")
        #expect(quality.video == "AVC")
        #expect(quality.audio == "DTS-HD.MA.5.1")
        #expect(quality.language == nil)
    }

    @Test func uhdHDRMovie() throws {
        let quality = Quality(try fixture("rambo"))
        #expect(quality.resolution == "2160p")
        #expect(quality.source == "UHD.BluRay")
        #expect(quality.video == "HDR10.HEVC.10bit")
        #expect(quality.audio == "TrueHD.7.1")
    }

    @Test func germanDualLanguageBluRay() throws {
        let quality = Quality(try fixture("nightmare"))
        #expect(quality.video == "VC-1")
        #expect(quality.audio == "DTS-HD.MA.7.1")
        #expect(quality.language == "German.DL")
    }

    @Test func dvdEpisode() throws {
        let info = try fixture("scrubs")
        let quality = Quality(info)
        #expect(quality.resolution == "576p")
        #expect(quality.source == "DVD")
        #expect(quality.language == "German.DL")
        #expect(info.containerTitle == nil)
    }
}
