import Testing
@testable import RipRenamerCore

/// Parks and Recreation S6 and S7: producer's cuts next to the broadcast ones.
struct ParksLaterSeasonsTests {
    private func file(_ id: Int, disc: Int, _ minutes: Int, _ seconds: Int) -> EpisodeFile {
        EpisodeFile(id: "t0\(id)", disc: disc, titleIndex: id, duration: Double(minutes * 60 + seconds))
    }

    private func sure(_ ids: [Int: Double], strength: Double = 1.0) -> ImageEvidence.FileEvidence {
        ImageEvidence.FileEvidence(similarity: ids, strength: strength)
    }

    /// "Moving Up (1)" and "(2)" are both listed with 44 min; the disc holds the finale at 43 and 53 min.
    private var finale: [EpisodeInfo] {
        [EpisodeInfo(id: 16, season: 6, number: 16, name: "Galentine's Day", runtime: 22),
         EpisodeInfo(id: 17, season: 6, number: 17, name: "Prom", runtime: 22),
         EpisodeInfo(id: 18, season: 6, number: 18, name: "Flu Season 2", runtime: 22),
         EpisodeInfo(id: 19, season: 6, number: 19, name: "One in 8,000", runtime: 22),
         EpisodeInfo(id: 20, season: 6, number: 20, name: "Moving Up (1)", runtime: 44),
         EpisodeInfo(id: 21, season: 6, number: 21, name: "Moving Up (2)", runtime: 44)]
    }

    @Test func aCombinedTwoParterInTwoCutsTakesBothEpisodes() {
        let files = [file(1, disc: 3, 43, 7), file(2, disc: 3, 21, 30), file(7, disc: 3, 52, 59)]
        let images = ["t01": sure([20: 1.0, 21: 0.99, 18: 0.08]), "t07": sure([20: 1.0, 21: 0.99, 19: 0.06]),
                      "t02": sure([19: 1.0])]
        let result = EpisodeAssigner.assign(files: files, season: 6, episodes: finale, images: images)
        #expect(result["t01"]?.episode?.number == 20)
        #expect(result["t01"]?.secondEpisode?.number == 21)
        #expect(result["t07"]?.alternateOf == "t01")
        #expect(result["t07"]?.secondEpisode?.number == 21)
        #expect(result["t07"]?.edition == "Extended")
        #expect(result["t02"]?.episode?.number == 19)
    }

    @Test func twoPartsOfTheSameLengthAreNotCombined() {
        let files = [file(1, disc: 3, 43, 7), file(2, disc: 3, 44, 0)]
        let images = ["t01": sure([20: 1.0, 21: 0.99]), "t02": sure([20: 1.0, 21: 0.99])]
        #expect(EpisodeAssigner.combinedEpisodes(files, season: 6, episodes: finale, images: images,
                                                 userEpisodes: [], pinned: [:]).isEmpty)
    }

    /// S7 disc 1: t00 is "Ron and Jammy" extended (27 min), t06 as broadcast with hardly readable credits.
    @Test func theLeftOverBroadcastCutOfTheFirstDiscGetsItsEpisode() {
        let episodes = (1...12).map { EpisodeInfo(id: $0, season: 7, number: $0, name: "E\($0)", runtime: 22) }
        let files = [file(0, disc: 1, 27, 6)] + (1...7).map { file($0, disc: 1, 21, 34) }
        var images = ["t00": sure([2: 1.0, 5: 0.15]), "t06": sure([2: 1.0, 9: 0.77], strength: 0.25)]
        for (title, number) in [(1, 1), (2, 3), (3, 4), (4, 5), (5, 6), (7, 7)] { images["t0\(title)"] = sure([number: 1.0]) }
        let result = EpisodeAssigner.assign(files: files, season: 7, episodes: episodes, images: images)
        #expect(result["t06"]?.episode?.number == 2)
        #expect(result["t00"]?.alternateOf == "t06")
        #expect(result["t00"]?.edition == "Extended")
        #expect(result["t07"]?.episode?.number == 7)
    }

    @Test func aSurplusFileTakesNoShortSpecial() {
        let episodes = [EpisodeInfo(id: 1, season: 6, number: 1, name: "A", runtime: 22, aired: "2013-10-01"),
                        EpisodeInfo(id: 2, season: 6, number: 2, name: "B", runtime: 22, aired: "2013-10-08"),
                        EpisodeInfo(id: 90, season: 0, number: 1, name: "Webisode", runtime: 2, aired: "2013-10-02")]
        let files = [file(0, disc: 1, 21, 35), file(1, disc: 1, 21, 35), file(2, disc: 1, 21, 34)]
        let images = ["t00": sure([1: 1.0]), "t02": sure([2: 1.0]), "t01": sure([2: 0.8, 1: 0.39], strength: 0.62)]
        let result = EpisodeAssigner.assign(files: files, season: 6, episodes: episodes, images: images)
        #expect(result["t01"]?.episode == nil)
        #expect(result["t01"]?.likelyExtra == false)
        #expect(result["t01"]?.notes.first?.contains("No episode left") == true)
    }
}
