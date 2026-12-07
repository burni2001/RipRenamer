import Testing
@testable import RipRenamerCore

@Suite struct TitleAndHubTests {
    @Test func titleLineMatchesDespiteOCRError() {
        let titles = [1: "Chips and Ice Cream", 2: "Hoots", 3: "Breezy Day"]
        let found = TitleMatcher.matches(text: ["ADVENTURE TIME", "Chips and lce Cream"], titles: titles)
        #expect(found == [1])
    }

    @Test func shortSingleWordTitlesAreIgnored() {
        #expect(TitleMatcher.matches(text: ["hoots"], titles: [2: "Hoots"]).isEmpty)
    }

    @Test func hubEpisodeIsDroppedFromEvidence() {
        func ev(_ hub: Double, _ own: Int, _ ownValue: Double) -> ImageEvidence.FileEvidence {
            ImageEvidence.FileEvidence(similarity: [21: hub, own: ownValue, 99: 0.3], strength: 0.9)
        }
        let images = ["a": ev(1, 4, 0.8), "b": ev(1, 5, 0.7), "c": ev(1, 6, 0.6)]
        let cleaned = EpisodeAssigner.removingHubs(images)
        #expect(cleaned["a"]?.similarity[21] == nil)
        #expect(cleaned["a"]?.similarity[4] == 1)
    }
}
