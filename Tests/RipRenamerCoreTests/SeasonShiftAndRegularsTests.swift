import Testing
@testable import RipRenamerCore

@Suite struct SeasonShiftAndRegularsTests {
    let aired = [EpisodeInfo(id: 51, season: 5, number: 1), EpisodeInfo(id: 52, season: 5, number: 2),
                 EpisodeInfo(id: 61, season: 6, number: 1), EpisodeInfo(id: 62, season: 6, number: 2),
                 EpisodeInfo(id: 64, season: 6, number: 4)]

    func probe(_ number: Int, points id: Int) -> OrderDetector.Probe {
        OrderDetector.Probe(season: 5, episode: number,
                            evidence: ImageEvidence.FileEvidence(similarity: [id: 1, 99: 0.1], strength: 0.9))
    }

    @Test func librarySeasonHoldsAnotherTVDBSeason() {
        #expect(OrderDetector.seasonShift(probes: [probe(1, points: 61), probe(4, points: 64)], aired: aired) == 6)
        #expect(OrderDetector.seasonShift(probes: [probe(1, points: 61)], aired: aired) == nil)
        #expect(OrderDetector.seasonShift(probes: [probe(1, points: 51), probe(2, points: 52)], aired: aired) == nil)
    }

    @Test func shiftedListRenumbersTheSeason() {
        let list = OrderDetector.shifted(aired, source: 6, target: 5)
        #expect(list.filter { $0.season == 5 }.map(\.id).sorted() == [61, 62, 64])
        #expect(!list.contains { $0.season == 6 })
    }

    @Test func namesInManyFilesAreRegulars() {
        let credits: [Int: CreditMatcher.Credits] = [
            1: .init(writers: ["Aaron Ehasz"]), 2: .init(writers: ["Ken Keeler"]), 3: .init(writers: ["Eric Horsted"])]
        let texts = [["Producer Aaron Ehasz", "Written by Ken Keeler"], ["Aaron Ehasz"], ["Aaron Ehasz", "Eric Horsted"], ["nothing"]]
        let regulars = CreditMatcher.regulars(texts: texts, credits: credits)
        #expect(regulars == ["aaron ehasz"])
        let scores = CreditMatcher.scores(text: texts[0], credits: credits, ignoring: regulars)
        #expect((scores[1] ?? 0) == 0)
        #expect((scores[2] ?? 0) > 0)
    }

    @Test func clearFileKeepsItsEpisodeAgainstDiscOrder() {
        let episodes = (1...4).map { EpisodeInfo(id: $0, season: 4, number: $0, runtime: 22) }
        // File "a" sits at disc position 2 but has no evidence; file "b" sits at position 3 and clearly is episode 2.
        let files = [EpisodeFile(id: "x", disc: 1, titleIndex: 1, duration: 22 * 60),
                     EpisodeFile(id: "a", disc: 1, titleIndex: 2, duration: 22 * 60),
                     EpisodeFile(id: "b", disc: 1, titleIndex: 3, duration: 22 * 60)]
        let images = ["b": ImageEvidence.FileEvidence(similarity: [2: 1, 3: 0.6, 1: 0.5, 4: 0.5], strength: 1)]
        let result = EpisodeAssigner.assign(files: files, season: 4, episodes: episodes, images: images)
        #expect(result["b"]?.episode?.id == 2)
        #expect(result["a"]?.episode?.id != 2)
    }

    @Test func evidenceForAnotherSeasonCapsConfidence() {
        let episodes = (1...3).map { EpisodeInfo(id: $0, season: 5, number: $0, runtime: 22) }
        let files = [EpisodeFile(id: "f", disc: 1, titleIndex: 1, duration: 22 * 60)]
        let images = ["f": ImageEvidence.FileEvidence(similarity: [601: 1, 1: 0.45, 2: 0.1], strength: 0.6)]
        let result = EpisodeAssigner.assign(files: files, season: 5, episodes: episodes, images: images)
        #expect((result["f"]?.confidence ?? 1) <= 0.5)
    }
}

@Suite struct TMDBRelabelTests {
    @Test func specialsByTitleAndSeasonsByDate() {
        let tvdb = [EpisodeInfo(id: 1, season: 0, number: 1, name: "Everybody Loves Hypnotoad", aired: "2007-11-27"),
                    EpisodeInfo(id: 2, season: 0, number: 2, name: "Bender's Big Score", aired: "2007-11-27"),
                    EpisodeInfo(id: 3, season: 6, number: 1, name: "Rebirth", aired: "2010-06-24"),
                    EpisodeInfo(id: 4, season: 6, number: 2, name: "In-A-Gadda-Da-Leela", aired: "2010-06-24"),
                    EpisodeInfo(id: 5, season: 6, number: 3, name: "Attack of the Killer App", aired: "2010-07-01")]
        let tmdb = TMDBSeries(tvID: 1, episodes: [
            TMDBEpisode(season: 0, number: 1, airDate: "2007-11-27", name: "Bender's Big Score"),
            TMDBEpisode(season: 5, number: 1, airDate: "2010-06-24"),
            TMDBEpisode(season: 5, number: 2, airDate: "2010-06-24"),
            TMDBEpisode(season: 5, number: 3, airDate: "2010-07-01")])
        let result = Dictionary(uniqueKeysWithValues: tmdb.relabel(tvdb).map { ($0.id, "\($0.season)x\($0.number)") })
        #expect(result[2] == "0x1")
        #expect(result[3] == "5x1")
        #expect(result[4] == "5x2")
        #expect(result[5] == "5x3")
    }
}
