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

@Suite struct ContestedEpisodeTests {
    @Test func twoFilesPointingToOneEpisodeAreNotPreChecked() {
        let episodes = (1...4).map { EpisodeInfo(id: $0, season: 1, number: $0, name: "E\($0)", runtime: 22) }
        let files = (0..<2).map { EpisodeFile(id: "f\($0)", disc: nil, titleIndex: $0, duration: 22 * 60) }
        let evidence = ImageEvidence.FileEvidence(similarity: [3: 1, 1: 0.1, 2: 0.1, 4: 0.1], strength: 1)
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: episodes, images: ["f0": evidence, "f1": evidence])
        #expect(result.values.filter { $0.episode?.id == 3 }.allSatisfy { $0.confidence <= 0.5 })
    }
}

@Suite struct TMDBNumberingTests {
    @Test func swappedNumberingIsFoundByAirDate() {
        let tmdb = TMDBSeries(tvID: 1, episodes: [
            TMDBEpisode(season: 1, number: 8, runtime: 22, airDate: "1998-12-15"),
            TMDBEpisode(season: 1, number: 9, runtime: 23, airDate: "1998-11-30"),
        ])
        let tvdb = EpisodeInfo(id: 1, season: 1, number: 8, aired: "1998-11-30")
        #expect(tmdb.episode(for: tvdb)?.number == 9)
    }

    @Test func matchingNumberingStaysAndSameDayPairsFallBackToNumber() {
        let tmdb = TMDBSeries(tvID: 1, episodes: [
            TMDBEpisode(season: 4, number: 19, airDate: "2019-05-09"),
            TMDBEpisode(season: 4, number: 20, airDate: "2019-05-09"),
        ])
        #expect(tmdb.episode(for: EpisodeInfo(id: 1, season: 4, number: 20, aired: "2019-05-09"))?.number == 20)
    }
}
