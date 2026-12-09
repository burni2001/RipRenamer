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
}
