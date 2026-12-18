import Foundation
import Testing
@testable import RipRenamerCore

/// Regression for the 0.3.6 report of Doctor Who S9 (discs 3 and 4): a two-part story's credits were thrown
/// away, a weak generic still became a "hub" that erased clear evidence, and an English bonus feature
/// took the place of a real episode.
@Suite struct DoctorWhoReportRegressionTests {
    private let runtimes = [47, 48, 44, 43, 46, 46, 46, 47, 46, 47, 55, 61]
    private var episodes: [EpisodeInfo] {
        runtimes.enumerated().map { EpisodeInfo(id: 100 + $0.offset + 1, season: 9, number: $0.offset + 1,
                                                name: "E\($0.offset + 1)", runtime: $0.element) }
    }

    private func file(_ id: String, disc: Int, title: Int, minutes: Double) -> EpisodeFile {
        EpisodeFile(id: id, disc: disc, titleIndex: title, duration: minutes * 60)
    }

    @Test func twoPartCreditsTieStillCountsAsEvidence() {
        // Writer and director of E07 and E08 found: both score 2, a few unrelated names score less.
        let evidence = CreditMatcher.evidence([107: 2, 108: 2, 110: 0.5, 105: 0.25, 101: 0])
        #expect((evidence?.strength ?? 0) >= 0.5)
        #expect(evidence?.similarity[107] == 1 && evidence?.similarity[108] == 1)
        #expect((evidence?.similarity[110] ?? 1) < 0.5)
    }

    @Test func tieBetweenThreeOrMoreStaysWeak() {
        let evidence = CreditMatcher.evidence([101: 2, 102: 2, 103: 2, 104: 0])
        #expect((evidence?.strength ?? 0) < 0.1)
    }

    @Test func weakEvidenceMakesNoHub() {
        func ev(_ own: Int, _ strength: Double) -> ImageEvidence.FileEvidence {
            ImageEvidence.FileEvidence(similarity: [105: 1, own: 0.5, 99: 0.1], strength: strength)
        }
        // One clear file for E05, two weak ones that only landed on E05 by chance.
        let cleaned = EpisodeAssigner.removingHubs(["a": ImageEvidence.FileEvidence(similarity: [105: 1, 106: 0], strength: 1),
                                                    "b": ev(102, 0.02), "c": ev(110, 0.43)])
        #expect(cleaned["a"]?.similarity[105] == 1)
        #expect((cleaned["a"]?.strength ?? 0) == 1)
    }

    @Test func reportScenarioAssignsE05AndATwoPartEpisode() {
        let files = [file("d3t3", disc: 3, title: 3, minutes: 45.78), file("d4t1", disc: 4, title: 1, minutes: 46),
                     file("d4t2", disc: 4, title: 2, minutes: 46.37), file("d4t3", disc: 4, title: 3, minutes: 55)]
        let generic: (Double) -> ImageEvidence.FileEvidence = { strength in
            ImageEvidence.FileEvidence(similarity: [105: 1, 102: 0.99, 110: 0.85, 108: 0.76], strength: strength)
        }
        // d3t3: clear credits for E05. d4t2: E07/E08 credits (tie) next to a weak generic still for E05/E10.
        let credits = CreditMatcher.evidence([107: 2, 108: 2, 110: 0.5, 105: 0, 106: 0, 109: 0])
        let tie = ImageEvidence.FileEvidence.combine(generic(0.43), credits)
        let images: [String: ImageEvidence.FileEvidence] = [
            "d3t3": ImageEvidence.FileEvidence(similarity: [105: 1, 109: 0, 110: 0], strength: 1),
            "d4t1": generic(0.02),
            "d4t2": tie!,
            "d4t3": ImageEvidence.FileEvidence(similarity: [111: 1, 105: 0.1], strength: 0.9)]
        let result = EpisodeAssigner.assign(files: files, season: 9, episodes: episodes, images: images)
        #expect(result["d3t3"]?.episode?.id == 105)
        #expect([107, 108].contains(result["d4t2"]?.episode?.id ?? 0))
        #expect(result["d4t3"]?.episode?.id == 111)
    }

    @Test func englishStereoFileAmongGermanSurroundIsAnOutlier() {
        func tracks(_ languages: [String], channels: Int) -> [AudioTrack] {
            languages.map { AudioTrack(codec: "dts", channels: channels, language: $0) }
        }
        let batch = ["a": tracks(["deu", "eng"], channels: 6), "b": tracks(["deu", "eng"], channels: 6),
                     "c": tracks(["deu", "eng"], channels: 6), "x": tracks(["eng"], channels: 2),
                     "d": tracks(["deu", "eng"], channels: 6)]
        let found = AudioOutlier.find(batch)
        #expect(Set(found.keys) == ["x"])
        #expect(AudioOutlier.find(["a": batch["a"]!, "x": batch["x"]!]).keys.sorted() == ["x"]) // clear-cut with two files
        let alike = ["a": batch["a"]!, "b": tracks(["deu"], channels: 6)]
        #expect(AudioOutlier.find(alike).isEmpty) // same channels: not clear-cut
        #expect(AudioOutlier.find(["a": batch["a"]!]).isEmpty)
    }

    @Test func outlierGetsNoEpisodeAndLeavesItsSlotFree() {
        let files = [file("a", disc: 4, title: 0, minutes: 59.3), file("b", disc: 4, title: 1, minutes: 61)]
        let result = EpisodeAssigner.assign(files: files, season: 9, episodes: episodes, outliers: ["a": "differs"])
        #expect(result["a"]?.episode == nil && result["a"]?.likelyExtra == true)
        #expect(result["b"]?.episode != nil)
    }

    /// 0.3.7 report: disc 4 titles 2 and 3 both carry the credits of E07/E08. The length alone put the
    /// earlier title on part 2; disc order puts it on part 1.
    @Test func tiedFilesOfOneDiscFollowTheTitleOrder() {
        let files = [file("d3t3", disc: 3, title: 3, minutes: 45.78), file("d4t1", disc: 4, title: 1, minutes: 46),
                     file("d4t2", disc: 4, title: 2, minutes: 46.37), file("d4t3", disc: 4, title: 3, minutes: 45.55),
                     file("d5t5", disc: 5, title: 5, minutes: 47)]
        let tie = CreditMatcher.evidence([107: 2, 108: 2, 110: 0.5, 105: 0, 106: 0, 109: 0])!
        let images: [String: ImageEvidence.FileEvidence] = [
            "d3t3": ImageEvidence.FileEvidence(similarity: [105: 1, 109: 0, 110: 0], strength: 1),
            "d4t1": ImageEvidence.FileEvidence(similarity: [109: 1, 110: 0, 107: 0], strength: 1),
            "d4t2": tie, "d4t3": tie,
            "d5t5": ImageEvidence.FileEvidence(similarity: [110: 1, 109: 0, 107: 0], strength: 1)]
        let result = EpisodeAssigner.assign(files: files, season: 9, episodes: episodes, images: images)
        #expect(result["d4t2"]?.episode?.id == 107)
        #expect(result["d4t3"]?.episode?.id == 108)
        #expect(result["d4t1"]?.episode?.id == 109) // stays on its own clear evidence
        #expect(result["d3t3"]?.episode?.id == 105)
        #expect(result["d5t5"]?.episode?.id == 110)
    }

    // MARK: Frames settle a credits tie

    @Test func creditsTieIsRememberedInTheEvidence() {
        let evidence = CreditMatcher.evidence([107: 2, 108: 2, 110: 0.5, 105: 0])
        #expect(evidence?.tied == [107, 108])
        #expect(CreditMatcher.evidence([107: 2, 108: 1, 110: 0.5])?.tied.isEmpty == true)
    }

    @Test func frameDistancesSettleATieOnlyWhenClear() {
        let clear = ImageEvidence.resolveTie(tied: [107, 108], distances: [107: 0.40, 108: 0.60, 110: 0.1])
        #expect(clear == [107: 1, 108: 0.5])
        #expect(ImageEvidence.resolveTie(tied: [107, 108], distances: [107: 0.58, 108: 0.60]) == nil)
        #expect(ImageEvidence.resolveTie(tied: [107, 108], distances: [107: 0.4]) == nil)
    }

    private func tiedFiles(t2: [Int: Double], t3: [Int: Double]) -> (files: [EpisodeFile], images: [String: ImageEvidence.FileEvidence]) {
        func evidence(_ own: [Int: Double]) -> ImageEvidence.FileEvidence {
            ImageEvidence.FileEvidence(similarity: own.merging([105: 0, 110: 0.25]) { a, _ in a }, strength: 1, tied: [107, 108])
        }
        return ([file("d3t3", disc: 3, title: 3, minutes: 45.78), file("d4t2", disc: 4, title: 2, minutes: 46.37),
                 file("d4t3", disc: 4, title: 3, minutes: 45.55)],
                ["d3t3": ImageEvidence.FileEvidence(similarity: [105: 1, 110: 0], strength: 1),
                 "d4t2": evidence(t2), "d4t3": evidence(t3)])
    }

    @Test func framesAgreeingWithDiscOrderRaiseConfidence() {
        let (files, images) = tiedFiles(t2: [107: 1, 108: 0.5], t3: [107: 0.5, 108: 1])
        let result = EpisodeAssigner.assign(files: files, season: 9, episodes: episodes, images: images)
        #expect(result["d4t2"]?.episode?.id == 107 && result["d4t3"]?.episode?.id == 108)
        #expect((result["d4t2"]?.confidence ?? 0) >= 0.8 && (result["d4t3"]?.confidence ?? 0) >= 0.8)
    }

    @Test func framesContradictingDiscOrderStayUnderTheAskThreshold() {
        let (files, images) = tiedFiles(t2: [107: 0.5, 108: 1], t3: [107: 1, 108: 0.5])
        let result = EpisodeAssigner.assign(files: files, season: 9, episodes: episodes, images: images)
        #expect(result["d4t2"]?.episode?.id == 108 && result["d4t3"]?.episode?.id == 107) // follows the frames
        #expect((result["d4t2"]?.confidence ?? 1) < Classifier.askThreshold)
        #expect((result["d4t3"]?.confidence ?? 1) < Classifier.askThreshold)
    }

    @Test func unsettledTieStillFollowsDiscOrder() {
        let (files, images) = tiedFiles(t2: [107: 1, 108: 1], t3: [107: 1, 108: 1])
        let result = EpisodeAssigner.assign(files: files, season: 9, episodes: episodes, images: images)
        #expect(result["d4t2"]?.episode?.id == 107 && result["d4t3"]?.episode?.id == 108)
        #expect((result["d4t2"]?.confidence ?? 1) < Classifier.askThreshold)
    }

    // MARK: - 0.3.13 report: S7 box, disc 1 title 2 (58:38) is the Christmas special of 2011

    private func seasonSeven() -> [EpisodeInfo] {
        let runtimes = [49, 46, 45, 42, 45, 45, 46, 42, 45, 45, 45, 45, 45]
        var list = runtimes.enumerated().map { index, runtime in
            EpisodeInfo(id: 700 + index + 1, season: 7, number: index + 1, name: "E\(index + 1)", runtime: runtime,
                        aired: index < 5 ? "2012-09-0\(index + 1)" : "2013-04-0\(index + 1)")
        }
        // Specials: the Christmas special of 2011 lies about 250 days before the season, outside the date window.
        list += [EpisodeInfo(id: 4195944, season: 0, number: 48, name: "Sternenhimmel", runtime: 58, aired: "2011-12-25"),
                 EpisodeInfo(id: 4378968, season: 0, number: 66, name: "Die Schneemänner", runtime: 60, aired: "2012-12-25"),
                 EpisodeInfo(id: 311603, season: 0, number: 2, name: "Die Weihnachtsinvasion", runtime: 59, aired: "2005-12-25"),
                 EpisodeInfo(id: 900, season: 0, number: 9, name: "Prequel", runtime: 3, aired: "2012-09-02")]
        return list
    }

    @Test func aFileThatFitsNoEpisodeLengthSeesAllSpecialsOfItsLength() {
        let candidates = EpisodeAssigner.candidates(season: 7, episodes: seasonSeven(), durations: [58.6 * 60])
        #expect(candidates.contains { $0.id == 4195944 })
        #expect(candidates.contains { $0.id == 311603 })
        // A file of the usual length keeps the date window.
        let normal = EpisodeAssigner.candidates(season: 7, episodes: seasonSeven(), durations: [45 * 60])
        #expect(!normal.contains { $0.id == 4195944 })
    }

    @Test func aDirectorSharedByEpisodeAndSpecialIsDecidedByLength() {
        let credits: [Int: CreditMatcher.Credits] = [
            707: .init(directors: ["Farren Blackburn"]), 4195944: .init(directors: ["Farren Blackburn"]),
            4378968: .init(directors: ["Saul Metzstein"]), 311603: .init(directors: ["James Hawes"])]
        let scores = CreditMatcher.scores(text: ["Farren Blackburn"], credits: credits)
        let evidence = CreditMatcher.evidence(scores)!
        let result = EpisodeAssigner.assign(files: [file("t02", disc: 1, title: 2, minutes: 58.6)], season: 7,
                                            episodes: seasonSeven(), images: ["t02": evidence])
        #expect(result["t02"]?.episode?.id == 4195944)
    }

    @Test func creditsDoNotOutweighAClearLengthMismatch() {
        // Only E07 is a candidate by credits, but the file is 12 minutes longer than listed: a suggestion only.
        let evidence = ImageEvidence.FileEvidence(similarity: [707: 1, 706: 0, 708: 0], strength: 1)
        let episodes = seasonSeven().filter { $0.season == 7 }
        let result = EpisodeAssigner.assign(files: [file("t02", disc: 2, title: 2, minutes: 58.6)], season: 7,
                                            episodes: episodes, images: ["t02": evidence])
        #expect(result["t02"]?.episode?.id == 707)
        #expect((result["t02"]?.confidence ?? 1) <= 0.5)
        #expect(result["t02"]?.notes.contains { $0.contains("Length") } == true)
    }

    @Test func specialsBelongToTheSeasonTheirPlacementSays() {
        var list = seasonSeven()
        for index in list.indices where list[index].id == 4195944 { list[index].airsBeforeSeason = 7; list[index].airsBeforeEpisode = 1 }
        for index in list.indices where list[index].id == 4378968 { list[index].airsBeforeSeason = 7; list[index].airsBeforeEpisode = 6 }
        // Placed before season 8 episode 1: the end of season 7. Placed in season 9: not ours, whatever its date.
        list.append(EpisodeInfo(id: 1001, season: 0, number: 70, name: "End of 7", runtime: 45, aired: "2013-12-25",
                                airsBeforeSeason: 8, airsBeforeEpisode: 1))
        list.append(EpisodeInfo(id: 1002, season: 0, number: 71, name: "Other", runtime: 45, aired: "2012-09-03",
                                airsBeforeSeason: 9, airsBeforeEpisode: 4))
        list.append(EpisodeInfo(id: 1003, season: 0, number: 72, name: "After", runtime: 45, aired: "2020-01-01",
                                airsAfterSeason: 7))
        // The usual length: placement alone makes the 2011 special a candidate, the date window is not needed.
        let ids = Set(EpisodeAssigner.candidates(season: 7, episodes: list, durations: [45 * 60]).map(\.id))
        #expect(ids.contains(4195944) && ids.contains(4378968) && ids.contains(1001) && ids.contains(1003))
        #expect(!ids.contains(1002))
        #expect(!ids.contains(311603)) // placed before season 2
    }

    @Test func placementFieldsAreReadFromTheEpisodeList() throws {
        let json = #"{"id":4195944,"seasonNumber":0,"number":48,"name":"Sternenhimmel","runtime":58,"aired":"2011-12-25","airsBeforeSeason":7,"airsBeforeEpisode":1,"airsAfterSeason":null}"#
        let record = try JSONDecoder().decode(TVDBClient.EpisodeRecord.self, from: Data(json.utf8))
        #expect(record.episode?.airsBeforeSeason == 7 && record.episode?.airsBeforeEpisode == 1)
        #expect(record.episode?.airsAfterSeason == nil)
    }

    // MARK: - 0.3.14 report: S8 box disc 6, 60:23 is the Christmas special "Last Christmas"

    private func seasonEight() -> [EpisodeInfo] {
        var list = (1...12).map { number in
            EpisodeInfo(id: 800 + number, season: 8, number: number, name: "E\(number)", runtime: 45,
                        aired: "2014-09-\(String(format: "%02d", number))")
        }
        // TheTVDB says 60 min, TMDB 49: the merged list keeps TMDB's and remembers the other.
        list.append(EpisodeInfo(id: 5050459, season: 0, number: 142, name: "Last Christmas", runtime: 49, aired: "2014-12-25",
                                airsBeforeSeason: 9, airsBeforeEpisode: 1, altRuntime: 60))
        list.append(EpisodeInfo(id: 4973481, season: 0, number: 131, name: "Into the Dalek", runtime: 11, aired: "2014-08-30",
                                airsBeforeSeason: 8, airsBeforeEpisode: 3))
        return list
    }

    @Test func eitherSourceRuntimeMayFitTheFile() {
        let file = EpisodeFile(id: "t00", disc: 6, titleIndex: 0, duration: 60.38 * 60)
        let result = EpisodeAssigner.assign(files: [file], season: 8, episodes: seasonEight())
        #expect(result["t00"]?.likelyExtra == false)
        #expect(!(result["t00"]?.notes.contains { $0.hasPrefix("Length") } ?? false))
        #expect(EpisodeInfo(id: 1, season: 0, number: 1, runtime: 49, altRuntime: 60).runtime(near: 60) == 60)
    }

    @Test func aFileTheUserCalledAnEpisodeIsNotCalledAnExtra() {
        // Nothing fits by length or credits; the user said it is an episode.
        let file = EpisodeFile(id: "t00", disc: 6, titleIndex: 0, duration: 90 * 60)
        let flagged = EpisodeAssigner.assign(files: [file], season: 8, episodes: seasonEight())
        #expect(flagged["t00"]?.likelyExtra == true)
        let declared = EpisodeAssigner.assign(files: [file], season: 8, episodes: seasonEight(), userEpisodes: ["t00"])
        #expect(declared["t00"]?.likelyExtra == false)
    }

    @Test func namesInManyCreditsCountLittle() {
        let leads = ["Peter Capaldi", "Jenna Coleman"]
        var credits: [Int: CreditMatcher.Credits] = [:]
        for number in 1...12 { credits[800 + number] = .init(guests: leads) }
        credits[5050459] = .init(directors: ["Paul Wilmshurst"], guests: leads)
        credits[4973481] = .init(guests: leads)
        let scores = CreditMatcher.scores(text: ["Peter Capaldi", "Jenna Coleman", "Paul Wilmshurst"], credits: credits)
        let evidence = CreditMatcher.evidence(scores)
        #expect(evidence != nil)
        let best = scores.max { $0.value < $1.value }
        #expect(best?.key == 5050459)
        // The leads add next to nothing: the director's points decide.
        #expect((scores[800 + 1] ?? 1) < 0.1 && (scores[4973481] ?? 1) < 0.1)
        #expect((evidence?.strength ?? 0) >= 0.9)
    }

    // MARK: - 0.3.15 report: S9 box disc 6, 56:13 is "The Husbands of River Song"

    @Test func specialsOnTheSameDayAreLinkedByTitle() {
        let tmdb = TMDBSeries(tvID: 1, episodes: [
            TMDBEpisode(season: 0, number: 127, runtime: 49, airDate: "2014-12-25", name: "Earth Conquest"),
            TMDBEpisode(season: 0, number: 142, runtime: 60, airDate: "2014-12-25", name: "Last Christmas"),
            TMDBEpisode(season: 0, number: 143, runtime: 13, airDate: "2014-12-25", name: "Doctor Who Extra: Last Christmas"),
            TMDBEpisode(season: 0, number: 144, runtime: 20, airDate: "2015-12-25", name: "Doctor Who Extra: The Husbands of River Song"),
            TMDBEpisode(season: 0, number: 148, runtime: 57, airDate: "2015-12-25", name: "The Husbands of River Song"),
            TMDBEpisode(season: 0, number: 149, runtime: 61, airDate: "2016-12-25", name: "The Return of Doctor Mysterio")])
        // German title shown, the original one kept.
        var husbands = EpisodeInfo(id: 5427092, season: 0, number: 148, name: "Besuch bei River Song", runtime: 56, aired: "2015-12-25")
        husbands.originalName = "The Husbands of River Song"
        #expect(tmdb.episode(for: husbands)?.number == 148)
        let christmas = EpisodeInfo(id: 5050459, season: 0, number: 142, name: "Last Christmas", runtime: 60, aired: "2014-12-25")
        #expect(tmdb.episode(for: christmas)?.number == 142)
        // Same day, no title that matches: no link instead of a guess.
        let unknown = EpisodeInfo(id: 1, season: 0, number: 300, name: "Something else", aired: "2014-12-25")
        #expect(tmdb.episode(for: unknown) == nil)
        // A single special on its day needs no title.
        let mysterio = EpisodeInfo(id: 2, season: 0, number: 149, name: "Die Rückkehr von Doctor Mysterio", aired: "2016-12-25")
        #expect(tmdb.episode(for: mysterio)?.number == 149)
        #expect(tmdb.applyRuntimes(to: [husbands]).first?.runtime == 57)
    }

    @Test func aPlacedSpecialWhoseLengthFitsIsTrustedWithoutCredits() {
        var list = (1...12).map { number in
            EpisodeInfo(id: 900 + number, season: 9, number: number, name: "E\(number)", runtime: number == 11 ? 55 : 46,
                        aired: "2015-10-\(String(format: "%02d", number))")
        }
        list.append(EpisodeInfo(id: 5427092, season: 0, number: 148, name: "Besuch bei River Song", runtime: 57, aired: "2015-12-25",
                                airsAfterSeason: 9))
        list.append(EpisodeInfo(id: 5486819, season: 0, number: 144, name: "Extra", runtime: 20, aired: "2015-12-25", airsAfterSeason: 9))
        list.append(EpisodeInfo(id: 5600000, season: 0, number: 149, name: "Mysterio", runtime: 61, aired: "2016-12-25",
                                airsAfterSeason: 10))
        // Credits read nothing useful: a 1 % lead for another special.
        let weak = ImageEvidence.FileEvidence(similarity: [5600000: 1, 904: 0.97, 903: 0.97], strength: 0.01)
        let file = EpisodeFile(id: "t01", disc: 6, titleIndex: 1, duration: 56.2 * 60)
        let result = EpisodeAssigner.assign(files: [file], season: 9, episodes: list, images: ["t01": weak])
        #expect(result["t01"]?.episode?.id == 5427092)
        #expect((result["t01"]?.confidence ?? 0) >= 0.7)
        #expect(!(result["t01"]?.notes.contains { $0.contains("point to another") || $0.contains("different episode") } ?? true))
    }

    // MARK: - 0.3.19 report: S13 Flux disc 1, three chapters and a making-of

    @Test func aMakingOfWithTheEvidenceOfChapterOneDoesNotTakeItsPlace() {
        let runtimes = [49, 47, 48, 49, 47, 51]
        let list = runtimes.enumerated().map { index, runtime in
            EpisodeInfo(id: 8766120 + index, season: 13, number: index + 1, name: "Chapter \(index + 1)", runtime: runtime)
        }
        func evidence(_ id: Int) -> ImageEvidence.FileEvidence { ImageEvidence.FileEvidence(similarity: [id: 1.0], strength: 0.9) }
        let files = [EpisodeFile(id: "t00", disc: 1, titleIndex: 0, duration: 48 * 60),
                     EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 47 * 60),
                     EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 25.6 * 60),
                     EpisodeFile(id: "t03", disc: 1, titleIndex: 3, duration: 49 * 60)]
        let images = ["t03": evidence(8766120), "t01": evidence(8766121), "t00": evidence(8766122), "t02": evidence(8766120)]
        let result = EpisodeAssigner.assign(files: files, season: 13, episodes: list, images: images)
        #expect(result["t03"]?.episode?.number == 1)
        #expect(result["t01"]?.episode?.number == 2)
        #expect(result["t00"]?.episode?.number == 3)
        #expect(result["t02"]?.likelyExtra == true)
        for id in ["t03", "t01", "t00"] { #expect((result[id]?.confidence ?? 0) >= 0.8) }
    }

    // MARK: - 0.3.21 report: Flux disc 2, a regular chapter against the special placed after the season

    @Test func aSpecialDoesNotOutscoreARegularEpisodeThatFitsLengthAndPosition() {
        let runtimes = [51, 60, 50, 54, 51, 60]
        var list = runtimes.enumerated().map { index, runtime in
            EpisodeInfo(id: 100 + index, season: 13, number: index + 1, name: "Chapter \(index + 1)", runtime: runtime,
                        aired: "2021-1\(index < 2 ? 0 : 1)-\(10 + index)")
        }
        list.append(EpisodeInfo(id: 900, season: 0, number: 158, name: "Eve of the Daleks", runtime: 59, aired: "2022-01-01", airsAfterSeason: 13))
        list.append(EpisodeInfo(id: 901, season: 0, number: 162, name: "Another special", runtime: 60, aired: "2022-04-17"))
        let files = [EpisodeFile(id: "d1t00", disc: 1, titleIndex: 0, duration: 51 * 60),
                     EpisodeFile(id: "d1t01", disc: 1, titleIndex: 1, duration: 60 * 60),
                     EpisodeFile(id: "d1t04", disc: 1, titleIndex: 4, duration: 54 * 60),
                     EpisodeFile(id: "d2t02", disc: 2, titleIndex: 2, duration: 59.9 * 60)]
        // Credits of the next-time trailer and of the chapter itself: the chapter has more of them than the special.
        let evidence = ImageEvidence.FileEvidence(similarity: [104: 0.98, 105: 0.76, 900: 0.65], strength: 0.32)
        let result = EpisodeAssigner.assign(files: files, season: 13, episodes: list, images: ["d2t02": evidence, "d1t04": ImageEvidence.FileEvidence(similarity: [103: 1.0], strength: 0.9)])
        #expect(result["d2t02"]?.episode?.number == 6)
        #expect(result["d2t02"]?.episode?.season == 13)
    }

    @Test func fluxDisc2WithExtrasInTheFolderPicksTheChapter() {
        let runtimes = [51, 60, 50, 57, 51, 60]
        var list = runtimes.enumerated().map { index, runtime in
            EpisodeInfo(id: 100 + index, season: 13, number: index + 1, name: "Chapter \(index + 1)", runtime: runtime,
                        aired: "2021-1\(index < 2 ? 0 : 1)-\(10 + index)")
        }
        list.append(EpisodeInfo(id: 900, season: 0, number: 158, name: "Eve of the Daleks", runtime: 59, aired: "2022-01-01", airsAfterSeason: 13))
        list.append(EpisodeInfo(id: 901, season: 0, number: 162, name: "Another special", runtime: 60, aired: "2022-04-17"))
        list.append(EpisodeInfo(id: 902, season: 0, number: 164, name: "A third special", runtime: 60, aired: "2022-10-23"))
        let files = [EpisodeFile(id: "d1t03", disc: 1, titleIndex: 3, duration: 51 * 60),
                     EpisodeFile(id: "d1t01", disc: 1, titleIndex: 1, duration: 60 * 60),
                     EpisodeFile(id: "d1t00", disc: 1, titleIndex: 0, duration: 50 * 60),
                     EpisodeFile(id: "d2t00", disc: 2, titleIndex: 0, duration: 10 * 60),
                     EpisodeFile(id: "d2t02", disc: 2, titleIndex: 2, duration: 59.9 * 60),
                     EpisodeFile(id: "d2t05", disc: 2, titleIndex: 5, duration: 18 * 60)]
        func strong(_ id: Int) -> ImageEvidence.FileEvidence { ImageEvidence.FileEvidence(similarity: [id: 1.0], strength: 0.9) }
        let images = ["d1t03": strong(100), "d1t01": strong(101), "d1t00": strong(102),
                      // E04 is claimed by a clip in the folder; for this file it fits length and position but credits don't show it.
                      "d2t05": strong(103),
                      "d2t02": ImageEvidence.FileEvidence(similarity: [104: 0.98, 105: 0.76, 900: 0.65, 103: 0.05], strength: 0.32)]
        let result = EpisodeAssigner.assign(files: files, season: 13, episodes: list, images: images)
        #expect(result["d2t02"]?.episode?.season == 13)
        #expect(result["d2t02"]?.episode?.number == 6)
    }

    // MARK: - 0.3.23 report: many discs

    private func specials() -> [EpisodeInfo] {
        [EpisodeInfo(id: 1, season: 0, number: 2, name: "The Christmas Invasion", runtime: 60, aired: "2005-12-25"),
         EpisodeInfo(id: 2, season: 0, number: 4, name: "The Runaway Bride", runtime: 64, aired: "2006-12-25"),
         EpisodeInfo(id: 3, season: 0, number: 18, name: "The Ultimate Guide", runtime: 59, aired: "2007-12-25"),
         EpisodeInfo(id: 4, season: 0, number: 129, name: "After Who Live", runtime: 45, aired: "2014-08-23"),
         EpisodeInfo(id: 5, season: 0, number: 144, name: "Extra: Husbands", runtime: 20, aired: "2015-12-25"),
         EpisodeInfo(id: 6, season: 0, number: 154, name: "Twice Upon a Time", runtime: 60, aired: "2017-12-25"),
         EpisodeInfo(id: 7, season: 0, number: 161, name: "The Power of the Doctor", runtime: 88, aired: "2022-10-23"),
         EpisodeInfo(id: 8, season: 0, number: 162, name: "The Star Beast", runtime: 57, aired: "2023-11-25"),
         EpisodeInfo(id: 9, season: 0, number: 163, name: "Wild Blue Yonder", runtime: 59, aired: "2023-12-02")]
    }

    @Test func aFileFarOffTheEpisodeLengthIsAnExtraEvenWithMatchingCredits() {
        // The Power of the Doctor: the 88 min film, a 46 min and a 44 min making-of with the film's credits.
        let evidence = ImageEvidence.FileEvidence(similarity: [7: 0.92], strength: 0.9)
        let files = [EpisodeFile(id: "t00", disc: 1, titleIndex: 0, duration: 88 * 60 + 7),
                     EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 46 * 60 + 27),
                     EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 44 * 60 + 35)]
        let result = EpisodeAssigner.assign(files: files, season: 0, episodes: specials(),
                                            images: ["t00": evidence, "t01": evidence, "t02": evidence])
        #expect(result["t00"]?.episode?.id == 7)
        // 46:27 + 44:35 = 91:02, within 5 % of the 88:07 file: the two are the parts of a split version.
        #expect(result["t01"]?.splitOf == "t00")
        #expect(result["t02"]?.splitOf == "t00")
        // Only flagged as possible duplicates: low confidence, not pre-selected, the whole file keeps the episode.
        #expect((result["t01"]?.confidence ?? 1) <= 0.5)
        #expect(result["t01"]?.notes.first?.hasPrefix("Possible duplicate") == true)
    }

    @Test func partsThatDoNotAddUpAreMakingOfs() {
        let evidence = ImageEvidence.FileEvidence(similarity: [7: 0.92], strength: 0.9)
        let files = [EpisodeFile(id: "t00", disc: 1, titleIndex: 0, duration: 88 * 60),
                     EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 30 * 60),
                     EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 20 * 60)]
        let result = EpisodeAssigner.assign(files: files, season: 0, episodes: specials(),
                                            images: ["t00": evidence, "t01": evidence, "t02": evidence])
        #expect(result["t01"]?.splitOf == nil)
        #expect(result["t01"]?.likelyExtra == true)
    }

    @Test func aSiblingOfTheNewSeriesPullsASpecialToItsOwnEra() {
        // 60th Anniversary disc: t02 is sure of E162 (credits), t01 has weak evidence split between 2005 and 2023.
        let sure = ImageEvidence.FileEvidence(similarity: [8: 1.0], strength: 0.9)
        let weak = ImageEvidence.FileEvidence(similarity: [1: 0.55, 8: 0.5], strength: 0.5)
        let files = [EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 57 * 60),
                     EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 57 * 60 + 24)]
        let result = EpisodeAssigner.assign(files: files, season: 0, episodes: specials(),
                                            images: ["t01": weak, "t02": sure])
        #expect(result["t02"]?.episode?.id == 8)
        #expect(result["t01"]?.episode?.id != 1)
    }

    @Test func specialsOfARelatedTMDBSeriesAreAdoptedByTitleAndDate() {
        var own = TMDBSeries(tvID: 1, episodes: [])
        let other = TMDBSeries(tvID: 2, episodes: [TMDBEpisode(season: 0, number: 1, runtime: 59, airDate: "2023-11-25",
                                                              directors: ["Rachel Talalay"], name: "The Star Beast")])
        let list = [EpisodeInfo(id: 8, season: 0, number: 162, name: "The Star Beast", runtime: 57, aired: "2023-11-25")]
        own.adoptForeignSpecials(from: other, for: list)
        #expect(own.credits(for: list)[8]?.directors == ["Rachel Talalay"])
        #expect(own.episode(for: list[0])?.tvID == 2)
    }

    @Test func aShortFileOnASeasonDiscIsAnExtraNotAnEpisode() {
        let list = (1...6).map { EpisodeInfo(id: 100 + $0, season: 13, number: $0, name: "C\($0)", runtime: 50) }
        let file = EpisodeFile(id: "t00", disc: 2, titleIndex: 0, duration: 15 * 60 + 34)
        let others = (1...3).map { EpisodeFile(id: "o\($0)", disc: 2, titleIndex: $0, duration: 50 * 60) }
        let result = EpisodeAssigner.assign(files: others + [file], season: 13, episodes: list, images: [:])
        #expect(result["t00"]?.likelyExtra == true)
    }

    @Test func noGuessAmongManySpecialsWithoutEvidence() {
        let file = EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 57 * 60 + 5)
        let result = EpisodeAssigner.assign(files: [file], season: 0, episodes: specials(), images: [:])
        #expect(result["t01"]?.episode == nil)
        #expect(result["t01"]?.likelyExtra == false)
    }

    @Test func clearlyOffLengthSkipsExtras() {
        #expect(EpisodeAssigner.clearlyOffLength(duration: 20 * 60, candidates: specials().filter { $0.runtime ?? 0 >= 57 }))
        #expect(!EpisodeAssigner.clearlyOffLength(duration: 57 * 60, candidates: specials()))
        #expect(!EpisodeAssigner.clearlyOffLength(duration: 57 * 60, candidates: []))
    }

    @Test func theThreeFilesOfASplitVersionAreNoHubAndKeepTheirEvidence() {
        // Whole file plus both parts all point to E161: that is no "hub" episode, the evidence must stay on it.
        let evidence = ImageEvidence.FileEvidence(similarity: [7: 1.0, 1: 0.11, 4: 0.08], strength: 0.9)
        let files = [EpisodeFile(id: "t00", disc: 1, titleIndex: 0, duration: 88 * 60 + 7),
                     EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 46 * 60 + 27),
                     EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 44 * 60 + 35)]
        let result = EpisodeAssigner.assign(files: files, season: 0, episodes: specials(),
                                            images: ["t00": evidence, "t01": evidence, "t02": evidence])
        #expect(result["t00"]?.episode?.id == 7)
        // The chosen candidate has the highest evidence component in the ranking.
        let rank = result["t00"]?.ranking ?? []
        #expect(rank.first?.contains("S00E161") == true)
        #expect(rank.first?.contains("evidence 1.00") == true)
        #expect(result["t01"]?.splitOf == "t00")
    }

    @Test func theFileWithFewerAudioTracksAndTheSameLengthIsAnAlternateVersion() {
        // 60th Anniversary D1: t02 (57:24, six tracks) and t01 (57:05, one track) are the same episode.
        let files = [EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 57 * 60 + 5, audioTrackCount: 1),
                     EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 57 * 60 + 24, audioTrackCount: 6)]
        let sure = ImageEvidence.FileEvidence(similarity: [8: 1.0], strength: 0.9)
        let result = EpisodeAssigner.assign(files: files, season: 0, episodes: specials(), images: ["t01": sure, "t02": sure])
        #expect(result["t01"]?.alternateOf == "t02")
        // The poorer file may share the episode of the richer one, flagged and capped.
        #expect(result["t01"]?.episode?.id == 8)
        #expect((result["t01"]?.confidence ?? 1) <= 0.5)
        #expect(result["t01"]?.notes.first?.hasPrefix("Possible duplicate of t02") == true)
        #expect(result["t02"]?.episode?.id == 8)
    }

    @Test func sameLengthWithEqualTracksOrOtherDiscsIsNoAlternate() {
        let a = EpisodeFile(id: "a", disc: 1, titleIndex: 0, duration: 3000, audioTrackCount: 2)
        let b = EpisodeFile(id: "b", disc: 1, titleIndex: 1, duration: 3010, audioTrackCount: 2)
        let c = EpisodeFile(id: "c", disc: 2, titleIndex: 0, duration: 3005, audioTrackCount: 6)
        #expect(EpisodeAssigner.alternateVersions([a, b], images: [:]).isEmpty)
        #expect(EpisodeAssigner.alternateVersions([a, c], images: [:]).isEmpty)
    }

    @Test func weakEvidenceAmongManySpecialsMakesNoGuess() {
        // 60th D3 t04 (29 min): evidence of 24 % strength spread over several specials is no evidence.
        let weak = ImageEvidence.FileEvidence(similarity: [4: 0.5, 8: 1.0, 9: 0.91], strength: 0.24)
        let list = specials() + (0..<6).map { EpisodeInfo(id: 200 + $0, season: 0, number: 300 + $0, name: "X\($0)", runtime: 30) }
        let file = EpisodeFile(id: "t04", disc: 3, titleIndex: 4, duration: 29 * 60 + 10, audioTrackCount: 1)
        let result = EpisodeAssigner.assign(files: [file], season: 0, episodes: list, images: ["t04": weak])
        #expect(result["t04"]?.episode == nil)
    }

    @Test func theRicherFileOfAnAlternatePairKeepsItsBestRankedEpisode() {
        // 60th D1: both files point to E154 (0.53) and E162 (0.47); with t01 out of the way, t02 takes its top-ranked E162.
        let evidence = ImageEvidence.FileEvidence(similarity: [6: 0.52, 8: 0.47], strength: 1.0)
        let files = [EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 57 * 60 + 5, audioTrackCount: 1),
                     EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 57 * 60 + 24, audioTrackCount: 6)]
        let result = EpisodeAssigner.assign(files: files, season: 0, episodes: specials(),
                                            images: ["t01": evidence, "t02": evidence])
        #expect(result["t01"]?.alternateOf == "t02")
        #expect(result["t02"]?.episode != nil)
        #expect(result["t02"]?.ranking.first?.contains("<- chosen") == true)
    }

    @Test func aLikelyExtraGetsOneClearNoteAndNoRanking() {
        // Power of the Doctor t03 (20 min) with the credits of the 88 min episode.
        let evidence = ImageEvidence.FileEvidence(similarity: [7: 1.0], strength: 1.0)
        let files = [EpisodeFile(id: "t00", disc: 1, titleIndex: 0, duration: 88 * 60),
                     EpisodeFile(id: "t03", disc: 1, titleIndex: 3, duration: 20 * 60 + 4)]
        let result = EpisodeAssigner.assign(files: files, season: 0, episodes: specials(),
                                            images: ["t00": evidence, "t03": evidence])
        #expect(result["t03"]?.likelyExtra == true)
        #expect(result["t03"]?.notes.count == 1)
        #expect(result["t03"]?.notes.first?.contains("The Power of the Doctor") == true)
        #expect(result["t03"]?.ranking.isEmpty == true)
    }

    @Test func aSeasonDiscWithOneCommentaryEpisodeHasNoDuplicates() {
        // Stargate SG-1 S8: four episodes of about 43 min on one disc, one with commentary tracks. No evidence ties
        // any two files to one episode, so none is an alternate version.
        let list = (1...4).map { EpisodeInfo(id: 300 + $0, season: 8, number: $0, name: "E\($0)", runtime: 43) }
        let files = [EpisodeFile(id: "t00", disc: 1, titleIndex: 0, duration: 43 * 60 + 5, audioTrackCount: 2),
                     EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 43 * 60 + 20, audioTrackCount: 6),
                     EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 42 * 60 + 50, audioTrackCount: 2),
                     EpisodeFile(id: "t03", disc: 1, titleIndex: 3, duration: 43 * 60 + 10, audioTrackCount: 2)]
        let weak = ImageEvidence.FileEvidence(similarity: [301: 0.4, 302: 0.3], strength: 0.2)
        for images in [[String: ImageEvidence.FileEvidence](), ["t00": weak, "t01": weak, "t02": weak, "t03": weak]] {
            let result = EpisodeAssigner.assign(files: files, season: 8, episodes: list, images: images)
            #expect(result.values.allSatisfy { $0.alternateOf == nil && $0.splitOf == nil })
        }
    }

    @Test func partsOnlySplitIfTheWholePointsToTheSameEpisode() {
        let a = ImageEvidence.FileEvidence(similarity: [7: 1.0], strength: 0.9)
        let other = ImageEvidence.FileEvidence(similarity: [8: 1.0], strength: 0.9)
        let files = [EpisodeFile(id: "t00", disc: 1, titleIndex: 0, duration: 88 * 60),
                     EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 46 * 60),
                     EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 44 * 60)]
        let result = EpisodeAssigner.assign(files: files, season: 0, episodes: specials(),
                                            images: ["t00": other, "t01": a, "t02": a])
        // Not parts of t00 (it is another episode); they only add up to the episode's listed length.
        #expect(result["t01"]?.splitOf != "t00")
    }

    @Test func sixSimilarEpisodesWithDifferentTrackCountsAreNoDuplicates() {
        // Stargate SG-1 S8 disc: every file points to its own episode; track counts differ (commentary).
        let list = (1...6).map { EpisodeInfo(id: 400 + $0, season: 8, number: $0, name: "E\($0)", runtime: 43) }
        let tracks = [6, 2, 2, 6, 2, 2]
        let files = (0..<6).map { EpisodeFile(id: "t0\($0)", disc: 1, titleIndex: $0, duration: Double(43 * 60 + $0 * 7), audioTrackCount: tracks[$0]) }
        var images: [String: ImageEvidence.FileEvidence] = [:]
        for k in 0..<6 { images["t0\(k)"] = ImageEvidence.FileEvidence(similarity: [401 + k: 1.0], strength: 0.9) }
        let result = EpisodeAssigner.assign(files: files, season: 8, episodes: list, images: images)
        #expect(result.values.allSatisfy { $0.alternateOf == nil && $0.splitOf == nil })
        #expect(result["t03"]?.episode?.number == 4)
    }

    // MARK: - Stargate SG-1 S1: the pilot as one long title

    private func sg1() -> [EpisodeInfo] {
        [EpisodeInfo(id: 501, season: 1, number: 1, name: "Children of the Gods (1)", runtime: 46),
         EpisodeInfo(id: 502, season: 1, number: 2, name: "Children of the Gods (2)", runtime: 46),
         EpisodeInfo(id: 503, season: 1, number: 3, name: "The Enemy Within", runtime: 44),
         EpisodeInfo(id: 504, season: 1, number: 4, name: "Emancipation", runtime: 44),
         EpisodeInfo(id: 505, season: 1, number: 5, name: "The Broca Divide", runtime: 44)]
    }

    @Test func aLongTitleThatFitsTwoPartEpisodesIsADoubleEpisode() {
        let files = [EpisodeFile(id: "t00", disc: 1, titleIndex: 0, duration: 97 * 60 + 7, doubleOnly: true),
                     EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 44 * 60 + 14),
                     EpisodeFile(id: "t02", disc: 1, titleIndex: 2, duration: 44 * 60 + 14),
                     EpisodeFile(id: "t03", disc: 1, titleIndex: 3, duration: 44 * 60 + 14)]
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: sg1(), images: [:])
        #expect(result["t00"]?.episode?.number == 1)
        #expect(result["t00"]?.secondEpisode?.number == 2)
        #expect((result["t00"]?.confidence ?? 1) <= 0.7)
        // The other files never get the two episodes of the double.
        #expect(result.filter { $0.key != "t00" }.allSatisfy { ($0.value.episode?.number ?? 3) >= 3 })
    }

    @Test func aLongTitleWithoutAReasonStaysUntyped() {
        let list = (1...5).map { EpisodeInfo(id: 600 + $0, season: 1, number: $0, name: "Ep \($0)", runtime: 46) }
        let files = [EpisodeFile(id: "t00", disc: 1, titleIndex: 0, duration: 97 * 60, doubleOnly: true),
                     EpisodeFile(id: "t01", disc: 1, titleIndex: 1, duration: 46 * 60)]
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: list, images: [:])
        #expect(result["t00"]?.episode == nil)
        #expect(result["t00"]?.secondEpisode == nil)
        // A play-all (the sum of many episodes) is not a double either.
        let playAll = EpisodeFile(id: "t09", disc: 1, titleIndex: 9, duration: 230 * 60, doubleOnly: true)
        #expect(EpisodeAssigner.assign(files: [playAll], season: 1, episodes: sg1(), images: [:])["t09"]?.secondEpisode == nil)
    }

    @Test func aDoubleEpisodeGetsBothNumbersInItsName() throws {
        let quality = Quality(try fixture("nightmare"))
        let name = SceneNameBuilder().episodeName(series: "Stargate SG-1", year: 1997, season: 1, episode: 1, endEpisode: 2,
                                                  title: "Children of the Gods", quality: quality)
        #expect(name.contains("Stargate.SG-1.1997.S01E01E02.Children.of.the.Gods"))
    }

    @Test func theLongPilotFitsOneEpisodeOfTheDVDOrder() {
        // Stargate SG-1 S1 in DVD order: the pilot is one 97 min episode, then 44 min episodes. Disc 1 = E01..E05,
        // disc 2 starts at E06, without a gap.
        var dvd = [EpisodeInfo(id: 701, season: 1, number: 1, name: "Children of the Gods", runtime: 97)]
        for n in 2...11 { dvd.append(EpisodeInfo(id: 700 + n, season: 1, number: n, name: "Ep " + String(n), runtime: 44)) }
        var files = [EpisodeFile(id: "d1t00", disc: 1, titleIndex: 0, duration: 97 * 60 + 7, doubleOnly: true)]
        for k in 1...4 { files.append(EpisodeFile(id: "d1t0" + String(k), disc: 1, titleIndex: k, duration: 44 * 60 + 14)) }
        for k in 0...5 { files.append(EpisodeFile(id: "d2t0" + String(k), disc: 2, titleIndex: k, duration: 44 * 60 + 14)) }
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: dvd, images: [:])
        #expect(result["d1t00"]?.episode?.number == 1)
        #expect(result["d1t00"]?.secondEpisode == nil)
        for k in 1...4 { #expect(result["d1t0" + String(k)]?.episode?.number == k + 1) }
        for k in 0...5 { #expect(result["d2t0" + String(k)]?.episode?.number == k + 6) }
    }

    @Test func aLongerPilotThanListedStillTakesTheFirstEpisode() {
        // Stargate SG-1 S1 (DVD order): E01 is listed with 90 min, the Blu-ray title runs 97:07.
        var dvd = [EpisodeInfo(id: 801, season: 1, number: 1, name: "Children of the Gods", runtime: 90)]
        for n in 2...5 { dvd.append(EpisodeInfo(id: 800 + n, season: 1, number: n, name: "Ep " + String(n), runtime: 45)) }
        var files = [EpisodeFile(id: "t00", disc: 1, titleIndex: 0, duration: 97 * 60 + 7, doubleOnly: true)]
        for k in 1...4 { files.append(EpisodeFile(id: "t0" + String(k), disc: 1, titleIndex: k, duration: 44 * 60 + 14)) }
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: dvd, images: [:])
        #expect(result["t00"]?.episode?.number == 1)
        #expect((result["t00"]?.confidence ?? 1) <= 0.7)
        #expect(result["t00"]?.notes.joined().contains("Longer than listed (97 min vs 90 min)") == true)
        for k in 1...4 { #expect(result["t0" + String(k)]?.episode?.number == k + 1) }
        // Not the first title of the disc and no evidence: stays untyped. A play-all length never fits.
        var later = files
        later[0] = EpisodeFile(id: "t00", disc: 1, titleIndex: 9, duration: 97 * 60, doubleOnly: true)
        #expect(EpisodeAssigner.assign(files: later, season: 1, episodes: dvd, images: [:])["t00"]?.episode == nil)
        let playAll = [EpisodeFile(id: "p", disc: 1, titleIndex: 0, duration: 230 * 60, doubleOnly: true)]
        #expect(EpisodeAssigner.assign(files: playAll, season: 1, episodes: dvd, images: [:])["p"]?.episode == nil)
    }

    // MARK: - Stargate SG-1 S10 D4: the last episode is title 0

    private func sg10() -> [EpisodeInfo] {
        (1...20).map { EpisodeInfo(id: 1000 + $0, season: 10, number: $0, name: "Ep " + String($0), runtime: 44) }
    }

    @Test func theLastEpisodeAsTitleZeroFollowsItsEvidence() {
        var files = [EpisodeFile(id: "t00", disc: 4, titleIndex: 0, duration: 43 * 60 + 35)]
        for k in 1...4 { files.append(EpisodeFile(id: "t0" + String(k), disc: 4, titleIndex: k, duration: 44 * 60)) }
        var images: [String: ImageEvidence.FileEvidence] = [
            "t00": .init(similarity: [1020: 0.73, 1019: 0.47, 1017: 0.15], strength: 0.9),
            "t03": .init(similarity: [1018: 1], strength: 0.9),
            "t04": .init(similarity: [1019: 1], strength: 0.9)]
        var result = EpisodeAssigner.assign(files: files, season: 10, episodes: sg10(), images: images)
        #expect(result["t00"]?.episode?.number == 20)
        // Another file with more evidence for the same episode takes it; the note names who and why.
        images["t02"] = .init(similarity: [1020: 0.8, 1017: 0.3], strength: 0.9)
        result = EpisodeAssigner.assign(files: files, season: 10, episodes: sg10(), images: images)
        #expect(result["t00"]?.episode?.number != 20)
        #expect(result["t00"]?.notes.contains { $0.hasPrefix("Ranks S10E20 higher, but title 2 of this batch has it") } == true)
    }

    @Test func aShortExtraAtTheEndOfTheDiscDoesNotTakeTheLastEpisode() {
        var files = [EpisodeFile(id: "t00", disc: 4, titleIndex: 0, duration: 43 * 60 + 35)]
        for k in 1...4 { files.append(EpisodeFile(id: "t0" + String(k), disc: 4, titleIndex: k, duration: 44 * 60)) }
        files.append(EpisodeFile(id: "t05", disc: 4, titleIndex: 5, duration: 15 * 60 + 20, audioTrackCount: 1))
        let images: [String: ImageEvidence.FileEvidence] = [
            "t00": .init(similarity: [1020: 0.73, 1019: 0.47, 1017: 0.15], strength: 0.9),
            "t03": .init(similarity: [1018: 1], strength: 0.9),
            "t04": .init(similarity: [1019: 1], strength: 0.9)]
        let result = EpisodeAssigner.assign(files: files, season: 10, episodes: sg10(), images: images)
        #expect(result["t00"]?.episode?.number == 20)
        #expect(result["t05"]?.episode == nil)
    }

    // MARK: - Stargate Atlantis S2 D2: a second file with weak frames for the same episode

    @Test func aFileThatLosesItsTopEpisodeFollowsTheDiscOrder() {
        let episodes = (1...20).map { EpisodeInfo(id: 2000 + $0, season: 2, number: $0, name: "Ep " + String($0), runtime: 44) }
        var files: [EpisodeFile] = []
        for k in [0, 1, 2, 3] { files.append(EpisodeFile(id: "t0" + String(k), disc: 2, titleIndex: k, duration: 43 * 60 + 45)) }
        let images: [String: ImageEvidence.FileEvidence] = [
            "t00": .init(similarity: [2006: 1, 2016: 0.22], strength: 0.9),
            "t02": .init(similarity: [2008: 1, 2012: 0.1], strength: 0.9),
            "t03": .init(similarity: [2006: 1, 2016: 0.5], strength: 0.5)]
        let result = EpisodeAssigner.assign(files: files, season: 2, episodes: episodes, images: images)
        #expect(result["t00"]?.episode?.number == 6)
        #expect(result["t03"]?.episode?.number == 9)
        #expect((result["t03"]?.confidence ?? 1) <= 0.6)
        #expect(result["t03"]?.notes.contains { $0.hasPrefix("Frames matched S02E06, which title 0 has with stronger evidence") } == true)
    }

    @Test func aCreditsTieSettledByFramesDoesNotShieldTheLoserFromDemotion() {
        // Atlantis S2D2 with the real flow: t00 was matched before (pinned); t03's credits tie E06 and E16
        // ("Damian Kindler" wrote both), the frames put E06 at 100 % and E16 at 50 %.
        let episodes = (1...20).map { EpisodeInfo(id: 2000 + $0, season: 2, number: $0, name: "Ep " + String($0), runtime: 44) }
        var files: [EpisodeFile] = []
        for k in 0...4 { files.append(EpisodeFile(id: "t0" + String(k), disc: 2, titleIndex: k, duration: 43 * 60 + 45)) }
        let images: [String: ImageEvidence.FileEvidence] = [
            "t00": .init(similarity: [2006: 1, 2016: 0.22], strength: 0.9),
            "t02": .init(similarity: [2008: 1, 2012: 0.1], strength: 0.9),
            "t03": .init(similarity: [2006: 1, 2016: 0.5], strength: 0.5, tied: [2006, 2016])]
        for pinned in [[String: Int](), ["t00": 2006, "t01": 2007, "t02": 2008, "t04": 2010]] {
            let result = EpisodeAssigner.assign(files: files, season: 2, episodes: episodes, images: images, pinned: pinned)
            #expect(result["t00"]?.episode?.number == 6)
            #expect(result["t03"]?.episode?.number == 9)
        }
    }

    @Test func aFileFarOutsideTheRunOfItsDiscIsFlagged() {
        let episodes = (1...22).map { EpisodeInfo(id: 3000 + $0, season: 3, number: $0, name: "Ep " + String($0), runtime: 44) }
        var files: [EpisodeFile] = []
        for k in 0...4 { files.append(EpisodeFile(id: "t0" + String(k), disc: 2, titleIndex: k, duration: 43 * 60 + 45)) }
        // Credits-only evidence puts t02 on E14; the others sit on E06, E07, E09, E10.
        let images: [String: ImageEvidence.FileEvidence] = [
            "t00": .init(similarity: [3006: 1], strength: 0.9), "t01": .init(similarity: [3007: 1], strength: 0.9),
            "t02": .init(similarity: [3014: 1], strength: 0.75),
            "t03": .init(similarity: [3009: 1], strength: 0.9), "t04": .init(similarity: [3010: 1], strength: 0.9)]
        let result = EpisodeAssigner.assign(files: files, season: 3, episodes: episodes, images: images)
        #expect(result["t02"]?.episode?.number == 14)
        #expect((result["t02"]?.confidence ?? 1) <= 0.6)
        #expect(result["t02"]?.notes.contains { $0.contains("far from the rest of disc 2") } == true)
        #expect(result["t00"]?.notes.contains { $0.contains("far from") } != true)
    }

    @Test func aFileFarOutsideTheRunTakesTheEpisodeThatClosesIt() {
        let episodes = (1...20).map { EpisodeInfo(id: 4000 + $0, season: 3, number: $0, name: "Ep " + String($0), runtime: 42) }
        var files: [EpisodeFile] = []
        for k in 0...4 { files.append(EpisodeFile(id: "t0" + String(k), disc: 2, titleIndex: k, duration: 43 * 60 + 30)) }
        let images: [String: ImageEvidence.FileEvidence] = [
            "t00": .init(similarity: [4006: 1], strength: 0.9), "t01": .init(similarity: [4007: 1], strength: 0.9),
            "t02": .init(similarity: [4008: 1], strength: 0.9), "t03": .init(similarity: [4009: 1], strength: 0.9),
            "t04": .init(similarity: [4014: 1, 4010: 0.54, 4009: 0.5], strength: 0.68)]
        let result = EpisodeAssigner.assign(files: files, season: 3, episodes: episodes, images: images)
        #expect(result["t04"]?.episode?.number == 10)
        #expect((result["t04"]?.confidence ?? 1) <= 0.7)
    }
}
