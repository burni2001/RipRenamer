import Testing
import Foundation
@testable import RipRenamerCore

@Suite struct UpdateCheckerTests {
    @Test func comparesVersionsNumerically() {
        #expect(AppVersion("0.10.0")! > AppVersion("0.9.5")!)
        #expect(AppVersion("v1.0")! == AppVersion("1.0.0")!)
        #expect(AppVersion("0.2.0")! > AppVersion("0.1.9")!)
        #expect(AppVersion("0.2.0-beta.1")! == AppVersion("0.2.0")!)
        #expect(AppVersion("abc") == nil)
        #expect(AppVersion("") == nil)
    }

    private let json = """
    {"tag_name":"v0.3.0","body":"Notes here","html_url":"https://github.com/burni2001/RipRenamer/releases/tag/v0.3.0",
     "assets":[{"name":"other.txt","browser_download_url":"https://example.com/o"},
               {"name":"RipRenamer.zip","browser_download_url":"https://example.com/RipRenamer.zip"}]}
    """

    @Test func parsesRelease() {
        let r = UpdateChecker.parseRelease(Data(json.utf8))
        #expect(r?.version == AppVersion("0.3.0"))
        #expect(r?.notes == "Notes here")
        #expect(r?.downloadURL.absoluteString == "https://example.com/RipRenamer.zip")
    }

    @Test func rejectsReleaseWithoutZip() {
        let noZip = #"{"tag_name":"v0.3.0","assets":[]}"#
        #expect(UpdateChecker.parseRelease(Data(noZip.utf8)) == nil)
        #expect(UpdateChecker.parseRelease(Data("{}".utf8)) == nil)
    }

    @Test func onlyNewerCounts() {
        let r = UpdateChecker.parseRelease(Data(json.utf8))
        #expect(UpdateChecker.newer(than: AppVersion("0.2.0")!, release: r) != nil)
        #expect(UpdateChecker.newer(than: AppVersion("0.3.0")!, release: r) == nil)
        #expect(UpdateChecker.newer(than: AppVersion("0.4.0")!, release: r) == nil)
    }
}
