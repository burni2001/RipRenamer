import Foundation
import Testing
@testable import RipRenamerCore

struct FakeSeriesDatabase: SeriesDatabase {
    var results: [String: [SeriesCandidate]]
    var episodeList: [Int: [EpisodeInfo]] = [:]

    func searchSeries(query: String, year: Int?) async throws -> [SeriesCandidate] {
        results["\(query)|\(year.map(String.init) ?? "-")"] ?? []
    }

    func episodes(seriesID: Int, order: EpisodeOrder, language: String) async throws -> [EpisodeInfo] {
        episodeList[seriesID] ?? []
    }
}

private func episodes(season: Int, count: Int, runtime: Int? = 45) -> [EpisodeInfo] {
    (1...count).map { EpisodeInfo(id: season * 100 + $0, season: season, number: $0, name: "Episode \($0)", runtime: runtime) }
}

private func file(_ disc: Int?, _ index: Int, minutes: Double = 46) -> EpisodeFile {
    EpisodeFile(id: "d\(disc ?? 0)t\(index)", disc: disc, titleIndex: index, duration: minutes * 60)
}

@Suite struct EpisodeAssignerTests {
    @Test func continuesAcrossDiscs() {
        // Like the real Doctor Who Series 1 rips: disc 1 has titles 2-4, disc 2 has 0-4, disc 3 has 0-2.
        let files = [file(2, 0), file(1, 3), file(1, 2), file(1, 4), file(2, 1), file(2, 2), file(2, 3),
                     file(2, 4), file(3, 0), file(3, 1), file(3, 2)]
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: episodes(season: 1, count: 13))
        #expect(result["d1t2"]?.episode?.number == 1)
        #expect(result["d1t4"]?.episode?.number == 3)
        #expect(result["d2t0"]?.episode?.number == 4)
        #expect(result["d3t2"]?.episode?.number == 11)
        #expect(result["d3t2"]?.confidence == 0.9)
    }

    @Test func ignoresOtherSeasons() {
        let list = episodes(season: 0, count: 3) + episodes(season: 2, count: 5)
        let result = EpisodeAssigner.assign(files: [file(1, 0)], season: 2, episodes: list)
        #expect(result["d1t0"]?.episode?.code == "S02E01")
    }

    @Test func missingFirstDiscIsAGuess() {
        let files = [file(2, 0), file(2, 1), file(2, 2), file(2, 3)]
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: episodes(season: 1, count: 13))
        #expect(result["d2t0"]?.episode?.number == 5)
        #expect((result["d2t0"]?.confidence ?? 1) < Classifier.askThreshold)
    }

    @Test func wrongLengthLowersConfidence() {
        let result = EpisodeAssigner.assign(files: [file(1, 0, minutes: 75)], season: 4,
                                            episodes: episodes(season: 4, count: 13, runtime: 50))
        #expect(result["d1t0"]?.episode?.number == 1)
        #expect((result["d1t0"]?.confidence ?? 1) < Classifier.askThreshold)
    }

    @Test func moreFilesThanEpisodes() {
        let result = EpisodeAssigner.assign(files: [file(1, 0), file(1, 1)], season: 1,
                                            episodes: episodes(season: 1, count: 1))
        #expect(result["d1t1"]?.episode == nil)
    }

    @Test func specialsArePickedByHand() {
        let result = EpisodeAssigner.assign(files: [file(1, 0)], season: 0, episodes: episodes(season: 0, count: 5))
        #expect(result["d1t0"]?.episode == nil)
    }
}

@Suite struct SeriesMatcherTests {
    @Test func sameNameNeedsReview() async throws {
        let database = FakeSeriesDatabase(results: ["Doctor Who|-": [
            SeriesCandidate(id: 76107, name: "Doctor Who", year: 1963),
            SeriesCandidate(id: 78804, name: "Doctor Who", year: 2005),
            SeriesCandidate(id: 436992, name: "Doctor Who", year: 2023)
        ]])
        let candidates = try await SeriesMatcher.match(query: "Doctor Who", year: nil, database: database)
        #expect(candidates.first?.id == 76107) // TheTVDB's order is kept on a tie
        #expect(SeriesMatcher.confidence(candidates) < Classifier.askThreshold)
    }

    @Test func yearDecides() async throws {
        let database = FakeSeriesDatabase(results: ["Doctor Who|2005": [
            SeriesCandidate(id: 76107, name: "Doctor Who", year: 1963),
            SeriesCandidate(id: 78804, name: "Doctor Who", year: 2005)
        ]])
        let candidates = try await SeriesMatcher.match(query: "Doctor Who", year: 2005, database: database)
        #expect(candidates.first?.id == 78804)
        #expect(SeriesMatcher.confidence(candidates) >= Classifier.askThreshold)
    }

    @Test func germanAlias() async throws {
        let database = FakeSeriesDatabase(results: ["Verrueckt nach Clara|-": [
            SeriesCandidate(id: 1, name: "Verrückt nach Clara", aliases: ["Crazy about Clara"])
        ]])
        let candidates = try await SeriesMatcher.match(query: "Verrueckt nach Clara", year: nil, database: database)
        #expect(candidates.first?.score ?? 0 >= 0.8)
    }

    @Test func languageFollowsAudio() {
        let german = Quality(resolution: nil, source: "DVD", video: "MPEG2", audio: nil, language: "German.DL")
        #expect(SeriesMatcher.language(for: german) == "deu")
        #expect(SeriesMatcher.language(for: nil) == "eng")
    }
}

@Suite struct TVDBDecodingTests {
    @Test func searchHit() throws {
        let json = #"{"status":"success","data":[{"objectID":"series-78804","tvdb_id":"78804","name":"Doctor Who","year":"2005","translations":{"deu":"Doctor Who","eng":"Doctor Who"},"aliases":["Doctor Who (2005)"]},{"objectID":"series-x","name":"No ID"}]}"#
        let envelope = try JSONDecoder().decode(TVDBClient.Envelope<[TVDBClient.SearchHit]>.self, from: Data(json.utf8))
        let candidates = (envelope.data ?? []).compactMap(\.candidate)
        #expect(candidates.count == 1)
        #expect(candidates.first?.id == 78804)
        #expect(candidates.first?.year == 2005)
    }

    @Test func episodesPage() throws {
        let json = #"{"status":"success","data":{"series":{"id":78804,"name":"Doctor Who"},"episodes":[{"id":303111,"seriesId":78804,"name":"Rose","aired":"2005-03-26","runtime":45,"seasonNumber":1,"number":1},{"id":1,"name":null,"seasonNumber":null,"number":2}]},"links":{"prev":null,"self":"x","next":null,"total_items":2,"page_size":500}}"#
        let envelope = try JSONDecoder().decode(TVDBClient.Envelope<TVDBClient.SeriesEpisodes>.self, from: Data(json.utf8))
        let list = (envelope.data?.episodes ?? []).compactMap(\.episode)
        #expect(list == [EpisodeInfo(id: 303111, season: 1, number: 1, name: "Rose", runtime: 45, aired: "2005-03-26")])
        #expect(envelope.links?.next == nil)
    }

    @Test func translatedEpisodes() throws {
        let json = #"{"status":"success","data":{"id":78804,"name":"Doctor Who (2005)","episodes":[{"id":303112,"name":"Das Ende der Welt","seasonNumber":1,"number":2}]},"links":{"next":null}}"#
        let envelope = try JSONDecoder().decode(TVDBClient.Envelope<TVDBClient.TranslatedEpisodes>.self, from: Data(json.utf8))
        #expect(envelope.data?.episodes?.first?.episode?.name == "Das Ende der Welt")
    }
}

@Suite struct EpisodeNameTests {
    @Test func doctorWhoEpisode() throws {
        let quality = Quality(try fixture("doctorwho"))
        let name = SceneNameBuilder().episodeName(series: "Doctor Who", year: 2005, season: 1, episode: 1,
                                                  title: "Rose", quality: quality)
        #expect(name == "Doctor.Who.2005.S01E01.Rose.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe")
    }

    @Test func germanDVDEpisodeWithoutTitle() throws {
        let quality = Quality(try fixture("scrubs"))
        let name = SceneNameBuilder().episodeName(series: "Scrubs", year: 2001, season: 1, episode: 12,
                                                  title: nil, quality: quality)
        #expect(name == "Scrubs.2001.S01E12.German.DL.576p.DVD.REMUX.MPEG4.AC3.2.0-boe")
    }
}
