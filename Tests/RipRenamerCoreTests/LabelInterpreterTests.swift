import Testing
@testable import RipRenamerCore

@Suite struct LabelInterpreterTests {
    private func series(_ id: Int, _ name: String) -> SeriesCandidate { SeriesCandidate(id: id, name: name) }
    private func database(_ names: [String: String]) -> FakeSeriesDatabase {
        // Search text -> the series name TheTVDB would answer with (only exact search texts find something).
        FakeSeriesDatabase(results: Dictionary(uniqueKeysWithValues: names.enumerated().map { index, pair in
            ("\(pair.key)|-", [series(index + 1, pair.value)])
        }))
    }

    @Test func queriesGoFromLongToShort() {
        #expect(SeriesNameSearch.queries(for: "Doctor Who - Aus der Zeit gefallen")
                == ["Doctor Who - Aus der Zeit gefallen", "Doctor Who", "Doctor", "Aus der Zeit gefallen"])
        #expect(SeriesNameSearch.queries(for: "Sherlock: Series 3").prefix(2) == ["Sherlock: Series 3", "Sherlock"])
    }

    @Test func remainderIsWhatTheSeriesNameLeaves() {
        #expect(SeriesNameSearch.remainder(of: "Doctor Who - Die komplette 10 Staffel", without: "Doctor Who") == "- Die komplette 10 Staffel")
        #expect(SeriesNameSearch.remainder(of: "Friends - The Complete Fifth Season", without: "Friends") == "- The Complete Fifth Season")
    }

    @Test func seasonAndDiscFromAnyLanguage() {
        #expect(LabelRemainder.analyze("Saison 4 DVD 3") == .init(season: 4, disc: 3, words: []))
        // Leftover words next to the number are harmless: they only serve as title hints and are ignored if they fit no title.
        for (text, season, disc) in [("- Die komplette 10. Staffel - Disc 1", 10, 1), ("- The Complete Fifth Season - Disc 1", 5, 1),
                                     ("Staffel 9 - Komplettbox - Disc 4", 9, 4), ("Season 2 CD 3", 2, 3)] {
            let result = LabelRemainder.analyze(text)
            #expect(result.season == season && result.disc == disc, "\(text)")
        }
        #expect(LabelRemainder.analyze("10th Season Teil 2").season == 10)
        #expect(LabelRemainder.analyze("Temporada 2").season == 2)
    }

    /// 0.3.46 report, "FARSCAPE_ST2_DISC_2": the season word and its number are written together.
    @Test func gluedSeasonAndDiscWords() async throws {
        #expect(LabelRemainder.analyze("ST2") == .init(season: 2, disc: nil, words: []))
        #expect(LabelRemainder.analyze("STAFFEL3 DVD4") == .init(season: 3, disc: 4, words: []))

        let label = DiscLabelParser.parse("FARSCAPE_ST2_DISC_2_t00.mkv")
        #expect(label.disc == 2 && label.titleIndex == 0)
        var cache: [String: [SeriesCandidate]] = [:]
        let found = try await SeriesNameSearch.resolve(title: label.title, year: nil, database: database(["Farscape": "Farscape"]),
                                                       cache: &cache)
        #expect(found?.series == "Farscape")
        #expect(LabelRemainder.analyze(found?.remainder ?? "").season == 2)
    }

    @Test func noNumbersMeansOnlyHints() {
        let result = LabelRemainder.analyze("- Aus der Zeit gefallen")
        #expect(result.season == nil && result.disc == nil && result.words == ["Aus", "der", "Zeit", "gefallen"])
    }

    @Test func longestKnownPrefixWins() async throws {
        let db = database(["Doctor Who": "Doctor Who", "Friends": "Friends", "Stargate SG-1": "Stargate SG-1",
                           "Sherlock": "Sherlock"])
        var cache: [String: [SeriesCandidate]] = [:]
        for (title, name, rest) in [
            ("Doctor Who - Aus der Zeit gefallen", "Doctor Who", "- Aus der Zeit gefallen"),
            ("Doctor Who - Die komplette 10 Staffel", "Doctor Who", "- Die komplette 10 Staffel"),
            ("Friends - The Complete Fifth Season - Disc 1", "Friends", "- The Complete Fifth Season - Disc 1"),
            ("Stargate SG-1 Saison 4 DVD 3", "Stargate SG-1", "Saison 4 DVD 3"),
            ("Sherlock: Series 3 - Disc 2", "Sherlock", "Series 3 - Disc 2")] {
            let found = try await SeriesNameSearch.resolve(title: title, year: nil, database: db, cache: &cache)
            #expect(found?.series == name, "\(title)")
            #expect(found?.remainder == rest, "\(title)")
        }
    }

    @Test func unknownSeriesStaysUnresolved() async throws {
        var cache: [String: [SeriesCandidate]] = [:]
        let found = try await SeriesNameSearch.resolve(title: "Nothing Known Here - Foo", year: nil, database: database([:]), cache: &cache)
        #expect(found == nil)
    }

    @Test func episodeTitleHintsMatchInAnyLanguageAndIgnoreTheRest() {
        let german = [EpisodeInfo(id: 1, season: 0, number: 5, name: "Aus der Zeit gefallen"),
                      EpisodeInfo(id: 2, season: 0, number: 6, name: "Der Tag des Doktors"),
                      EpisodeInfo(id: 3, season: 1, number: 1, name: "Rose")]
        let english = [EpisodeInfo(id: 1, season: 0, number: 5, name: "Twice Upon a Time"),
                       EpisodeInfo(id: 2, season: 0, number: 6, name: "The Day of the Doctor"),
                       EpisodeInfo(id: 3, season: 1, number: 1, name: "Rose")]
        #expect(TitleHint.resolve(words: ["Aus", "der", "Zeit", "gefallen"], in: [german, english])?.id == 1)
        #expect(TitleHint.resolve(words: ["Der", "Tag", "des", "Doktors"], in: [german, english])?.id == 2)
        #expect(TitleHint.resolve(words: ["Twice", "Upon", "a", "Time"], in: [english])?.id == 1)
        #expect(TitleHint.resolve(words: ["Die", "komplette"], in: [german, english]) == nil)
        // Extra words around the title are ignored.
        #expect(TitleHint.resolve(words: ["Special", "Der", "Tag", "des", "Doktors", "Extended"], in: [german])?.id == 2)
    }

    @Test func parserReadsTheGermanBoxLabel() {
        let label = DiscLabelParser.parse("Doctor Who - Die komplette 10. Staffel - Disc 1_t02.mkv")
        #expect(label.season == 10 && label.disc == 1 && label.titleIndex == 2)
        #expect(label.title == "Doctor Who")
    }

    /// 0.3.9 report, "Doctor Who - Die komplette 10. Staffel - Disc 1": t02 is the pilot, t03 the Christmas special.
    @Test func seasonTenBoxTakesTheNearbyChristmasSpecial() {
        var episodes = (1...12).map { EpisodeInfo(id: 1000 + $0, season: 10, number: $0, name: "E\($0)", runtime: 50,
                                                  aired: $0 == 1 ? "2017-04-15" : "2017-05-\(String(format: "%02d", min($0 + 5, 28)))") }
        episodes.append(EpisodeInfo(id: 2000, season: 0, number: 20, name: "Special", runtime: 60, aired: "2016-12-25"))
        let files = [EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 50 * 60 + 4),
                     EpisodeFile(id: "t03", disc: 1, titleIndex: 3, duration: 60 * 60 + 30)]
        let result = EpisodeAssigner.assign(files: files, season: 10, episodes: episodes)
        #expect(result["t02"]?.episode?.id == 1001)
        #expect(result["t03"]?.episode?.id == 2000, "\(result["t03"]?.ranking ?? [])")
    }
}
