import Testing
@testable import RipRenamerCore

/// A disc name without a season ("Peacekeeper t00") on files far longer than season 1's episodes.
@Suite struct SeasonByLengthTests {
    /// Two seasons of 50 minutes and a two-part miniseries listed as season 5.
    let episodes: [EpisodeInfo] = (1...2).flatMap { season in
        (1...22).map { EpisodeInfo(id: season * 100 + $0, season: season, number: $0, runtime: 50) }
    } + [EpisodeInfo(id: 501, season: 5, number: 1, runtime: 88), EpisodeInfo(id: 502, season: 5, number: 2, runtime: 91),
         EpisodeInfo(id: 1, season: 0, number: 1, runtime: 45), EpisodeInfo(id: 2, season: 0, number: 2, runtime: 60)]

    @Test func featureLengthFilesFindTheirSeason() {
        let durations: [Double] = [5502, 5503]
        #expect(EpisodeAssigner.inferredSeason(episodes: episodes, durations: durations) == 5)
        let files = durations.enumerated().map {
            EpisodeFile(id: "t0\($0.offset)", disc: nil, titleIndex: $0.offset, duration: $0.element, audioTrackCount: 6)
        }
        let result = EpisodeAssigner.assign(files: files, season: 5, episodes: episodes)
        #expect(result["t00"]?.episode?.id == 501)
        #expect(result["t01"]?.episode?.id == 502)
    }

    @Test func ordinaryLengthsKeepSeasonOne() {
        #expect(EpisodeAssigner.inferredSeason(episodes: episodes, durations: [3000, 3010]) == nil)
        // One file of season 1 is enough to keep the season.
        #expect(EpisodeAssigner.inferredSeason(episodes: episodes, durations: [3000, 5502]) == nil)
    }

    @Test func twoJoinedEpisodesKeepSeasonOne() {
        #expect(EpisodeAssigner.inferredSeason(episodes: episodes, durations: [6000]) == nil)
    }

    @Test func severalFittingSeasonsStayOpen() {
        let other = episodes + [EpisodeInfo(id: 601, season: 6, number: 1, runtime: 90),
                                EpisodeInfo(id: 602, season: 6, number: 2, runtime: 90)]
        #expect(EpisodeAssigner.inferredSeason(episodes: other, durations: [5502, 5503]) == nil)
    }

    @Test func seasonNeedsAnEpisodeForEveryFile() {
        #expect(EpisodeAssigner.inferredSeason(episodes: episodes, durations: [5502, 5503, 5500]) == nil)
    }
}
