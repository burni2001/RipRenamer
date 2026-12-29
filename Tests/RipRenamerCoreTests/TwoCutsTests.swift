import Testing
@testable import RipRenamerCore

/// Parks and Recreation S1: the disc holds "Rock Show" twice, as broadcast (21:49) and extended (26:50).
struct TwoCutsTests {
    private let episodes = [22, 22, 22, 22, 22, 27].enumerated().map {
        EpisodeInfo(id: $0.offset + 1, season: 1, number: $0.offset + 1, name: "E\($0.offset + 1)", runtime: $0.element)
    }

    private func files() -> [EpisodeFile] {
        ([21 * 60 + 49, 22 * 60, 22 * 60, 22 * 60, 22 * 60, 22 * 60, 26 * 60 + 50] as [Int]).enumerated().map {
            EpisodeFile(id: "t0\($0.offset)", disc: nil, titleIndex: $0.offset, duration: Double($0.element),
                        audioTrackCount: $0.offset == 6 ? 3 : 4)
        }
    }

    private func images() -> [String: ImageEvidence.FileEvidence] {
        var images = ["t00": ImageEvidence.FileEvidence(similarity: [6: 1.0, 4: 0.15, 2: 0], strength: 1.0),
                      "t06": ImageEvidence.FileEvidence(similarity: [6: 1.0, 2: 0.25, 4: 0.18], strength: 1.0)]
        for index in 1...5 { images["t0\(index)"] = ImageEvidence.FileEvidence(similarity: [index: 1.0], strength: 1.0) }
        return images
    }

    @Test func theShorterCutIsAnAlternateVersionOfTheListedOne() {
        let result = EpisodeAssigner.assign(files: files(), season: 1, episodes: episodes, images: images())
        #expect(result["t06"]?.episode?.number == 6)
        #expect((result["t06"]?.confidence ?? 0) >= Classifier.askThreshold)
        #expect(result["t06"]?.edition == "Extended")
        #expect(result["t00"]?.edition == nil)
        #expect(result["t00"]?.alternateOf == "t06")
        #expect(result["t00"]?.episode?.number == 6)
        #expect(result["t00"]?.likelyExtra == false)
        #expect((result["t00"]?.confidence ?? 1) <= 0.5)
        for index in 1...5 { #expect(result["t0\(index)"]?.episode?.number == index) }
    }

    @Test func theEditionFollowsTheEpisodeTitle() {
        let quality = Quality(resolution: "1080p", source: "BluRay", video: "AVC", audio: "DTS-HD.MA.5.1", language: nil)
        let name = SceneNameBuilder().episodeName(series: "Parks and Recreation", year: 2009, season: 1, episode: 6,
                                                  title: "Rock Show", edition: "Extended", quality: quality)
        #expect(name.hasPrefix("Parks.and.Recreation.2009.S01E06.Rock.Show.Extended.1080p"))
    }

    @Test func anEpisodeKeepsItsEditionWhenRenamedAgain() {
        #expect(Edition.ofEpisode(fileName: "Show.S01E06.Rock.Show.Extended.1080p-boe.mkv", title: "Rock Show") == "Extended")
        #expect(Edition.ofEpisode(fileName: "Show.S01E06.Directors.Cut.mkv", title: nil) == "Directors.Cut")
        #expect(Edition.ofEpisode(fileName: "Show.S02E01.The.Final.Cut.mkv", title: "The Final Cut") == nil)
        #expect(Edition.ofEpisode(fileName: "Extended.Family.S01E01.Pilot.mkv", title: "Pilot") == nil)
    }

    @Test func weakEvidenceOrSimilarLengthsAreNoSecondCut() {
        var weak = images()
        weak["t00"] = ImageEvidence.FileEvidence(similarity: [6: 1.0], strength: 0.6)
        #expect(EpisodeAssigner.otherCuts(files(), season: 1, episodes: episodes, images: weak,
                                          userEpisodes: [], pinned: [:]).isEmpty)
        var similar = files()
        similar[0].duration = 25 * 60 + 30
        #expect(EpisodeAssigner.otherCuts(similar, season: 1, episodes: episodes, images: images(),
                                          userEpisodes: [], pinned: [:]).isEmpty)
    }
}
