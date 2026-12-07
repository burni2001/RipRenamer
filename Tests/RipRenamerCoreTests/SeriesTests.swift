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
        #expect((result["d3t2"]?.confidence ?? 0) >= Classifier.askThreshold)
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

    @Test func specialOnDiscDoesNotShiftLaterEpisodes() {
        // Disc 1: episode 1, a 75-minute special, then episodes 2 and 3.
        var list = (1...13).map {
            EpisodeInfo(id: 400 + $0, season: 4, number: $0, runtime: 45, aired: "2008-04-\(String(format: "%02d", $0 + 1))")
        }
        list.append(EpisodeInfo(id: 9, season: 0, number: 4, name: "Voyage of the Damned", runtime: 72, aired: "2007-12-25"))
        list.append(EpisodeInfo(id: 10, season: 0, number: 1, runtime: 60, aired: "1990-01-01"))
        let files = [file(1, 0), file(1, 1, minutes: 75), file(1, 2), file(1, 3)]
        let result = EpisodeAssigner.assign(files: files, season: 4, episodes: list)
        #expect(result["d1t0"]?.episode?.number == 1)
        #expect(result["d1t1"]?.episode?.id == 9)
        #expect(result["d1t1"]?.notes.contains("Special") == true)
        #expect(result["d1t2"]?.episode?.number == 2)
        #expect(result["d1t3"]?.episode?.number == 3)
    }

    @Test func farAwaySpecialsAreNoCandidates() {
        var list = episodes(season: 1, count: 3).map { episode -> EpisodeInfo in
            var episode = episode
            episode.aired = "2005-04-0\(episode.number)"
            return episode
        }
        list.append(EpisodeInfo(id: 1, season: 0, number: 1, aired: "2005-06-18"))
        list.append(EpisodeInfo(id: 2, season: 0, number: 2, aired: "2010-12-25"))
        #expect(EpisodeAssigner.candidates(season: 1, episodes: list).map(\.id) == [101, 102, 103, 1])
    }

    @Test func framesOverruleWrongDiscOrder() {
        // The disc has episodes 1 and 2 in swapped order; the stills say so clearly.
        let files = [file(1, 0), file(1, 1)]
        let images = [
            "d1t0": ImageEvidence.FileEvidence(similarity: [101: 0, 102: 1], strength: 1),
            "d1t1": ImageEvidence.FileEvidence(similarity: [101: 1, 102: 0], strength: 1),
        ]
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: episodes(season: 1, count: 2),
                                            images: images)
        #expect(result["d1t0"]?.episode?.number == 2)
        #expect(result["d1t1"]?.episode?.number == 1)
        #expect(result["d1t0"]?.notes.contains("Credits or frames point to this episode") == true)
    }

    @Test func weakFramesKeepDiscOrder() {
        let files = [file(1, 0), file(1, 1)]
        let images = [
            "d1t0": ImageEvidence.FileEvidence(similarity: [101: 0.9, 102: 1], strength: 0.05),
            "d1t1": ImageEvidence.FileEvidence(similarity: [101: 1, 102: 0.9], strength: 0.05),
        ]
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: episodes(season: 1, count: 2),
                                            images: images)
        #expect(result["d1t0"]?.episode?.number == 1)
        #expect(result["d1t1"]?.episode?.number == 2)
    }

    @Test func fileOfWrongLengthIsFlaggedAsExtra() {
        // Three episodes of 45 min plus a 12 min clip on the disc.
        let files = [file(1, 0), file(1, 1), file(1, 2), file(1, 3, minutes: 12)]
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: episodes(season: 1, count: 13))
        #expect(result["d1t3"]?.likelyExtra == true)
        #expect((result["d1t3"]?.confidence ?? 1) < Classifier.askThreshold)
        #expect(result["d1t0"]?.likelyExtra == false)
        #expect(result["d1t2"]?.likelyExtra == false)
    }

    @Test func extraWithoutCreditsWhileEpisodesHaveThem() {
        // All episodes are 45 min, so the length alone doesn't tell; the extra has no matching credits.
        let files = [file(1, 0, minutes: 51), file(1, 1), file(1, 2), file(1, 3)]
        let images: [String: ImageEvidence.FileEvidence] = [
            "d1t1": .init(similarity: [102: 1, 101: 0], strength: 1),
            "d1t2": .init(similarity: [103: 1, 101: 0], strength: 1),
            "d1t3": .init(similarity: [104: 1, 101: 0], strength: 1),
        ]
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: episodes(season: 1, count: 13), images: images)
        #expect(result["d1t0"]?.likelyExtra == true)
        #expect(result["d1t1"]?.likelyExtra == false)
    }

    @Test func moreFilesThanEpisodesAreExtras() {
        let result = EpisodeAssigner.assign(files: [file(1, 0), file(1, 1)], season: 1, episodes: episodes(season: 1, count: 1))
        #expect(result["d1t1"]?.likelyExtra == true)
    }

    @Test func clearLeadGivesConfidenceEvenWhenDiscOrderIsOff() {
        // Only one title of a disc is in the folder, so disc order says episode 1, but length and credits say 13.
        var list = episodes(season: 1, count: 13, runtime: 43)
        list[12].runtime = 48
        let images = ["d1t0": ImageEvidence.FileEvidence(similarity: [113: 1, 101: 0], strength: 1)]
        let result = EpisodeAssigner.assign(files: [file(1, 0, minutes: 48)], season: 1, episodes: list, images: images)
        #expect(result["d1t0"]?.episode?.number == 13)
        #expect((result["d1t0"]?.confidence ?? 0) >= Classifier.askThreshold)
    }

    @Test func specialsDiscMatchesByLengthAndCredits() {
        let list = [
            EpisodeInfo(id: 1, season: 0, number: 9, name: "The Next Doctor", runtime: 61, aired: "2008-12-25"),
            EpisodeInfo(id: 2, season: 0, number: 13, name: "Planet of the Dead", runtime: 59, aired: "2009-04-11"),
            EpisodeInfo(id: 3, season: 0, number: 14, name: "The Waters of Mars", runtime: 63, aired: "2009-11-15"),
            EpisodeInfo(id: 4, season: 0, number: 19, name: "Tardisode 01", runtime: 1, aired: "2006-04-08"),
            EpisodeInfo(id: 5, season: 0, number: 20, name: "Music of the Spheres", runtime: 7, aired: "2008-07-27"),
        ]
        let files = [file(1, 0, minutes: 63.4), file(1, 1, minutes: 61.7), file(1, 2, minutes: 65)]
        // Lengths alone can't tell the three apart; the credits can.
        let images = [
            "d1t0": ImageEvidence.FileEvidence(similarity: [1: 0, 2: 0, 3: 1], strength: 0.9),
            "d1t1": ImageEvidence.FileEvidence(similarity: [1: 1, 2: 0, 3: 0], strength: 0.9),
            "d1t2": ImageEvidence.FileEvidence(similarity: [1: 0, 2: 1, 3: 0], strength: 0.9),
        ]
        let result = EpisodeAssigner.assign(files: files, season: 0, episodes: list, images: images)
        #expect(result["d1t0"]?.episode?.id == 3)
        #expect(result["d1t1"]?.episode?.id == 1)
        #expect(result["d1t2"]?.episode?.id == 2)
    }

    @Test func clearCreditsOutweighWrongListedRuntime() {
        // The file is 62 min. Special 2 is listed with 73 min, special 1 with 61 min, but the credits say special 2.
        let list = [
            EpisodeInfo(id: 1, season: 0, number: 1, name: "Fits the length", runtime: 61, aired: "2023-12-09"),
            EpisodeInfo(id: 2, season: 0, number: 2, name: "Fits the credits", runtime: 73, aired: "2010-01-01"),
        ]
        let images = ["d1t0": ImageEvidence.FileEvidence(similarity: [2: 1, 1: 0.3], strength: 0.5)]
        let result = EpisodeAssigner.assign(files: [file(1, 0, minutes: 62)], season: 0, episodes: list, images: images)
        #expect(result["d1t0"]?.episode?.id == 2)
        #expect(result["d1t0"]?.likelyExtra == false)
        #expect(result["d1t0"]?.ranking.first?.contains("<- chosen") == true)
    }

    @Test func missingTitlesShiftDiscPositionsAndAreCorrected() {
        // Titles 0-3 of disc 1 were moved away: the folder holds disc 1 title 4 and disc 2 titles 0-4,
        // which are really episodes 5 to 10. Credits pin down the first four files; the last one is ambiguous.
        let files = [file(1, 4), file(2, 0), file(2, 1), file(2, 2), file(2, 3), file(2, 4)]
        let list = episodes(season: 1, count: 13)
        func evidence(_ id: Int, strength: Double = 1) -> ImageEvidence.FileEvidence {
            ImageEvidence.FileEvidence(similarity: [id: 1, id - 1: 0.2, id + 1: 0.2], strength: strength)
        }
        let images = [
            "d1t4": evidence(105), "d2t0": evidence(106), "d2t1": evidence(107), "d2t2": evidence(108),
            // Two-parter with almost the same cast: weak evidence for 109 and 110.
            "d2t4": ImageEvidence.FileEvidence(similarity: [109: 0.85, 110: 0.9], strength: 0.3),
        ]
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: list, images: images)
        #expect(result["d2t3"]?.episode?.number == 9)
        #expect(result["d2t4"]?.episode?.number == 10)
        #expect((result["d2t4"]?.confidence ?? 0) >= Classifier.askThreshold)
    }

    @Test func offsetNeedsTwoAgreeingFiles() {
        let files = [file(1, 4), file(2, 0)]
        let list = episodes(season: 1, count: 13)
        let one = ["d1t4": ImageEvidence.FileEvidence(similarity: [105: 1, 104: 0.2], strength: 1)]
        let assigned = EpisodeAssigner.assign(files: files, season: 1, episodes: list, images: one)
        #expect(EpisodeAssigner.estimatedOffset(files: files, season: 1, episodes: list, images: one, assigned: assigned) == 0)
    }

    @Test func episodeWithoutCreditsDataIsNotFavouredOverClearEvidence() {
        // Special 2 has no credits data at all; the file's credits clearly point to special 1.
        let list = [
            EpisodeInfo(id: 1, season: 0, number: 1, name: "Has data", runtime: 60, aired: "2009-12-25"),
            EpisodeInfo(id: 2, season: 0, number: 2, name: "No data", runtime: 62, aired: "2023-12-09"),
        ]
        let images = ["d1t0": ImageEvidence.FileEvidence(similarity: [1: 1], strength: 0.66)]
        let result = EpisodeAssigner.assign(files: [file(1, 0, minutes: 62)], season: 0, episodes: list, images: images)
        #expect(result["d1t0"]?.episode?.id == 1)
    }

    @Test func specialsCandidatesSkipShorts() {
        let list = [
            EpisodeInfo(id: 1, season: 0, number: 9, runtime: 61),
            EpisodeInfo(id: 4, season: 0, number: 19, runtime: 1),
            EpisodeInfo(id: 6, season: 0, number: 21, runtime: 90),
            EpisodeInfo(id: 7, season: 1, number: 1, runtime: 61),
        ]
        let ids = EpisodeAssigner.candidates(season: 0, episodes: list, durations: [62 * 60]).map(\.id)
        #expect(ids == [1])
    }

    @Test func specialsDiscWithoutAnySpecialOfThatLength() {
        let list = [EpisodeInfo(id: 4, season: 0, number: 19, runtime: 1)]
        let result = EpisodeAssigner.assign(files: [file(1, 0)], season: 0, episodes: list)
        #expect(result["d1t0"]?.episode == nil)
    }
}

@Suite struct HungarianTests {
    @Test func findsBestTotal() {
        // Greedy would take 0.9 for row 0 and leave row 1 with 0.1.
        let result = Hungarian.maximize([[0.9, 0.8], [0.85, 0.1]])
        #expect(result == [1, 0])
    }

    @Test func moreRowsThanColumns() {
        let result = Hungarian.maximize([[0.2], [0.9], [0.5]])
        #expect(result == [nil, 0, nil])
    }

    @Test func moreColumnsThanRows() {
        #expect(Hungarian.maximize([[0.1, 0.2, 0.9]]) == [2])
    }
}

@Suite struct ImageEvidenceTests {
    @Test func clearWinner() {
        let evidence = ImageEvidence.evaluate(["a": [1: 0.2, 2: 0.8, 3: 0.9]])["a"]
        #expect(evidence?.similarity[1] == 1)
        #expect(evidence?.similarity[3] == 0)
        #expect(evidence?.strength == 1)
    }

    @Test func closeCallIsWeak() {
        let evidence = ImageEvidence.evaluate(["a": [1: 0.50, 2: 0.51, 3: 0.9]])["a"]
        #expect((evidence?.strength ?? 1) < 0.1)
    }

    @Test func stillThatMatchesEverythingIsDiscounted() {
        // Still 9 is close to every file (a dark picture); each file's own still is only slightly closer.
        let distances: [String: [Int: Double]] = [
            "a": [1: 0.80, 2: 0.88, 3: 0.88, 9: 0.81],
            "b": [1: 0.88, 2: 0.80, 3: 0.88, 9: 0.81],
            "c": [1: 0.88, 2: 0.88, 3: 0.80, 9: 0.81],
        ]
        let evidence = ImageEvidence.evaluate(distances)
        for (file, id) in [("a", 1), ("b", 2), ("c", 3)] {
            #expect(evidence[file]?.similarity[id] == 1)
            #expect((evidence[file]?.similarity[9] ?? 1) < 1)
        }
    }

    @Test func singleStillIsNoEvidence() {
        #expect(ImageEvidence.evaluate(["a": [1: 0.3]])["a"] == nil)
    }
}

@Suite struct LibraryIndexTests {
    let library = LibraryIndex(entries: [
        LibraryIndex.parse(URL(fileURLWithPath: "/Volumes/Medien/Serien/Doctor Who (2005)")),
        LibraryIndex.parse(URL(fileURLWithPath: "/Volumes/Medien/Serien/Futurama [tvdbid-73871]")),
        LibraryIndex.parse(URL(fileURLWithPath: "/Volumes/Medien/Serien/Scrubs")),
    ])
    let doctorWho = [SeriesCandidate(id: 76107, name: "Doctor Who", year: 1963),
                     SeriesCandidate(id: 78804, name: "Doctor Who", year: 2005),
                     SeriesCandidate(id: 436992, name: "Doctor Who", year: 2023)]

    @Test func parsesYearAndID() {
        #expect(library.entries[0].name == "Doctor Who")
        #expect(library.entries[0].year == 2005)
        #expect(library.entries[1].name == "Futurama")
        #expect(library.entries[1].tvdbID == 73871)
        #expect(library.entries[2].year == nil)
    }

    @Test func yearPicksSeries() {
        #expect(library.preferredCandidate(for: "Doctor Who", among: doctorWho)?.id == 78804)
        #expect(library.isInLibrary(doctorWho[1], query: "Doctor Who"))
        #expect(!library.isInLibrary(doctorWho[0], query: "Doctor Who"))
    }

    @Test func idPicksSeries() {
        let candidates = [SeriesCandidate(id: 73871, name: "Futurama", year: 1999),
                          SeriesCandidate(id: 1, name: "Futurama", year: 2020)]
        #expect(library.preferredCandidate(for: "futurama", among: candidates)?.id == 73871)
    }

    @Test func folderWithoutYearDoesNotDecide() {
        let candidates = [SeriesCandidate(id: 1, name: "Scrubs", year: 2001),
                          SeriesCandidate(id: 2, name: "Scrubs", year: 2025)]
        #expect(library.preferredCandidate(for: "Scrubs", among: candidates) == nil)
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

@Suite struct SeriesNameYearTests {
    @Test func yearMovesOutOfTheName() {
        #expect(SeriesMatcher.splitYear("Doctor Who (2005)").0 == "Doctor Who")
        #expect(SeriesMatcher.splitYear("Doctor Who (2005)").1 == 2005)
        #expect(SeriesMatcher.splitYear("Doctor Who (2023)").1 == 2023)
        #expect(SeriesMatcher.splitYear("Doctor Who").1 == nil)
        #expect(SeriesMatcher.splitYear("Blade Runner 2049").1 == nil)
        #expect(SeriesMatcher.splitYear("(2005)").0 == "(2005)")
    }

    @Test func candidateKeepsNameYear() throws {
        let json = #"{"data":[{"tvdb_id":"449991","name":"Doctor Who (2023)","year":"2024"}]}"#
        let envelope = try JSONDecoder().decode(TVDBClient.Envelope<[TVDBClient.SearchHit]>.self, from: Data(json.utf8))
        let candidate = try #require(envelope.data?.first?.candidate)
        #expect(candidate.name == "Doctor Who")
        #expect(candidate.year == 2023)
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

    @Test func searchHitDetails() throws {
        let json = #"{"data":[{"tvdb_id":"78804","name":"Doctor Who","year":"2005","image_url":"https://artworks.thetvdb.com/banners/posters/78804-1.jpg","network":"BBC One","country":"gbr","overview":"The Doctor…","overviews":{"deu":"Der Doktor…","eng":"The Doctor…"}}]}"#
        let envelope = try JSONDecoder().decode(TVDBClient.Envelope<[TVDBClient.SearchHit]>.self, from: Data(json.utf8))
        let candidate = try #require(envelope.data?.first?.candidate)
        #expect(candidate.imageURL?.absoluteString == "https://artworks.thetvdb.com/banners/posters/78804-1.jpg")
        #expect(candidate.network == "BBC One")
        #expect(candidate.country == "gbr")
        #expect(candidate.overview == "Der Doktor…")
    }

    @Test func episodeImage() throws {
        let json = #"{"data":{"episodes":[{"id":303111,"name":"Rose","seasonNumber":1,"number":1,"image":"/banners/episodes/78804/303111.jpg"}]}}"#
        let envelope = try JSONDecoder().decode(TVDBClient.Envelope<TVDBClient.SeriesEpisodes>.self, from: Data(json.utf8))
        let episode = envelope.data?.episodes?.first?.episode
        #expect(episode?.imageURL?.absoluteString == "https://artworks.thetvdb.com/banners/episodes/78804/303111.jpg")
    }

    @Test func artworkURL() {
        #expect(TVDBClient.artworkURL(nil) == nil)
        #expect(TVDBClient.artworkURL("") == nil)
        #expect(TVDBClient.artworkURL("banners/x.jpg")?.absoluteString == "https://artworks.thetvdb.com/banners/x.jpg")
        #expect(TVDBClient.artworkURL("https://example.org/a.jpg")?.absoluteString == "https://example.org/a.jpg")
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

@Suite struct RuntimeTests {
    @Test func toleranceIsThreeMinutes() {
        let episode = EpisodeInfo(id: 1, season: 1, number: 1, runtime: 45)
        func score(_ minutes: Double) -> Double {
            EpisodeAssigner.runtimeScore(file: EpisodeFile(id: "a", disc: 1, titleIndex: 0, duration: minutes * 60),
                                         episode: episode)
        }
        #expect(score(47.5) == 1)
        #expect(score(42.2) == 1)
        #expect(score(49.5) == 0.3)
        #expect(score(53) == 0)
    }

    @Test func tmdbRuntimesReplaceTheTVDBs() throws {
        let json = #"{"episodes":[{"season_number":1,"episode_number":1,"runtime":44,"air_date":"2005-03-26","crew":[{"job":"Writer","name":"Russell T Davies"},{"job":"Director","name":"Keith Boak"},{"job":"Producer","name":"Phil Collinson"}],"guest_stars":[{"name":"Camille Coduri"}]},{"season_number":1,"episode_number":2,"runtime":null},{"season_number":0,"episode_number":7,"runtime":60,"air_date":"2005-12-25"}]}"#
        let details = try JSONDecoder().decode(TMDBClient.SeasonDetails.self, from: Data(json.utf8))
        let series = TMDBSeries(tvID: 57243, episodes: details.tmdbEpisodes)
        let list = [
            EpisodeInfo(id: 1, season: 1, number: 1, runtime: 45),
            EpisodeInfo(id: 2, season: 1, number: 2, runtime: 45),
            EpisodeInfo(id: 3, season: 0, number: 2, runtime: 45, aired: "2005-12-25"),
        ]
        #expect(series.applyRuntimes(to: list).map(\.runtime) == [44, 45, 60])
        let credits = series.credits(for: list)[1]
        #expect(credits?.writers == ["Russell T Davies"])
        #expect(credits?.directors == ["Keith Boak"])
        #expect(credits?.guests == ["Camille Coduri"])
    }

    @Test func episodeStills() throws {
        let json = #"{"id":1,"stills":[{"file_path":"/a.jpg"},{"file_path":"/b.jpg"},{"file_path":"/c.jpg"},{"file_path":"/d.jpg"},{"file_path":"/e.jpg"}]}"#
        let images = try JSONDecoder().decode(TMDBClient.EpisodeImages.self, from: Data(json.utf8))
        #expect(images.urls.count == 4)
        #expect(images.urls.first?.absoluteString == "https://image.tmdb.org/t/p/w780/a.jpg")
    }

    @Test func findResult() throws {
        let json = #"{"movie_results":[],"tv_results":[{"id":57243,"name":"Doctor Who"}]}"#
        #expect(try JSONDecoder().decode(TMDBClient.FindResult.self, from: Data(json.utf8)).tv_results.first?.id == 57243)
    }
}

@Suite struct FrameWindowTests {
    @Test func skipsRecapAndTrailer() {
        let window = FrameExtractor.window(duration: 45 * 60)
        #expect(window.start == 60)
        #expect(window.length == TimeInterval(45 * 60 - 210))
    }

    @Test func shortFilesWhole() {
        #expect(FrameExtractor.window(duration: 5 * 60).length == nil)
    }
}

@Suite struct CreditMatcherTests {
    let credits: [Int: CreditMatcher.Credits] = [
        1: .init(writers: ["Russell T Davies"], directors: ["Keith Boak"], guests: ["Camille Coduri", "Noel Clarke"]),
        2: .init(writers: ["Russell T Davies"], directors: ["Euros Lyn"], guests: ["Zoë Wanamaker", "Simon Day"]),
        3: .init(writers: ["Mark Gatiss"], directors: ["Euros Lyn"], guests: ["Simon Callow", "Eve Myles"]),
    ]

    @Test func directorAndCastDecide() throws {
        let text = ["WRITTEN BY", "RUSSELL T DAVIES", "Directed by EUROS LYN", "Cassandra ZOE WANAMAKER", "Steward SIMON DAY"]
        let scores = CreditMatcher.scores(text: text, credits: credits)
        #expect(scores[2]! > scores[1]!)
        #expect(scores[2]! > scores[3]!)
        let evidence = try #require(CreditMatcher.evidence(scores))
        #expect(evidence.similarity[2] == 1)
        #expect(evidence.strength >= 0.6)
        #expect(CreditMatcher.foundNames(text: text, credits: credits) == ["Euros Lyn", "Russell T Davies", "Simon Day", "Zoë Wanamaker"])
    }

    @Test func sharedNameAloneIsNotEnough() {
        let scores = CreditMatcher.scores(text: ["Written by Russell T Davies"], credits: credits)
        #expect(CreditMatcher.evidence(scores) == nil || (CreditMatcher.evidence(scores)?.strength ?? 1) < 0.6)
    }

    @Test func noTextNoEvidence() {
        #expect(CreditMatcher.evidence(CreditMatcher.scores(text: [], credits: credits)) == nil)
    }

    @Test func partOfANameDoesNotCount() {
        // "Simon Day" must not match inside "Simon Daytona".
        let scores = CreditMatcher.scores(text: ["SIMON DAYTONA"], credits: credits)
        #expect(scores[2] == 0)
    }

    @Test func normalize() {
        #expect(CreditMatcher.normalize("Zoë  WANAMAKER!") == "zoe wanamaker")
    }
}

@Suite struct EvidenceCombineTests {
    @Test func strongerEvidenceWins() {
        let credits = ImageEvidence.FileEvidence(similarity: [1: 0, 2: 1], strength: 0.9)
        let frames = ImageEvidence.FileEvidence(similarity: [1: 1, 2: 0], strength: 0.1)
        let combined = ImageEvidence.FileEvidence.combine(frames, credits)
        #expect((combined?.similarity[2] ?? 0) > (combined?.similarity[1] ?? 1))
        #expect(combined?.strength == 0.9)
    }

    @Test func oneSideOnly() {
        let frames = ImageEvidence.FileEvidence(similarity: [1: 1], strength: 0.4)
        #expect(ImageEvidence.FileEvidence.combine(frames, nil) == frames)
        #expect(ImageEvidence.FileEvidence.combine(nil, frames) == frames)
    }
}
