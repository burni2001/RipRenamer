import Foundation
import Testing
@testable import RipRenamerCore

private func title(_ id: String, minutes: Double, label: DiscLabel, layout: String = "a") -> DiscTitle {
    DiscTitle(id: id, duration: minutes * 60, label: label, trackLayout: layout)
}

@Suite struct ClassifierTests {
    let series = DiscLabel(title: "Breaking Bad", season: 1, disc: 1)
    let movie = DiscLabel(title: "The Matrix")

    @Test func seriesDiscWithPlayAllAndExtra() {
        let result = Classifier.classify(disc: [
            title("t00", minutes: 174, label: series, layout: "all"),
            title("t01", minutes: 58, label: series),
            title("t02", minutes: 48, label: series),
            title("t03", minutes: 47, label: series, layout: "b"),
            title("t04", minutes: 21, label: series, layout: "c"),
            title("t05", minutes: 4, label: series, layout: "d")
        ])
        #expect(result["t00"]?.kind == .playAll)
        #expect(result["t01"]?.kind == .episode)
        #expect(result["t04"]?.kind == .episode)
        #expect(result["t05"]?.kind == .extra)
    }

    /// "FARSCAPE_ST2_DISC_5": four 46-minute episodes and a 3:04:00 title; two episodes look like copies.
    @Test func playAllCountsLookAlikeEpisodes() {
        let label = DiscLabel(title: "Farscape St2", disc: 5)
        var titles = (0..<4).map {
            DiscTitle(id: "t0\($0)", duration: 46 * 60, label: label, trackLayout: "a",
                      fileSize: $0 < 2 ? 9_280_000_000 : 9_300_000_000 + Int64($0) * 20_000_000)
        }
        titles.append(DiscTitle(id: "t04", duration: 184 * 60, label: label, trackLayout: "a"))
        let result = Classifier.classify(disc: titles)
        #expect(result["t04"]?.kind == .playAll)
        for id in ["t00", "t01", "t02", "t03"] {
            #expect(result[id]?.kind == .episode, "\(id)")
            #expect(result[id]?.possibleDuplicateOf == nil, "\(id)")
        }
    }

    @Test func singleLongTitleOnSeriesDiscNeedsReview() {
        // The real Doctor Who rip: one 75-minute title on a "Series 4" disc.
        let result = Classifier.classify(disc: [
            title("t00", minutes: 75, label: DiscLabel(title: "Doctor Who", season: 4, disc: 1))
        ])
        #expect(result["t00"]?.kind == .unknown)
        #expect(result["t00"]?.needsReview == true)
    }

    @Test func movieDisc() {
        let result = Classifier.classify(disc: [
            title("t00", minutes: 136, label: movie),
            title("t01", minutes: 3, label: movie, layout: "b")
        ])
        #expect(result["t00"]?.kind == .movie)
        #expect(result["t00"]?.needsReview == false)
        #expect(result["t01"]?.kind == .extra)
    }

    @Test func twoCutsOfAMovieNeedReview() {
        let result = Classifier.classify(disc: [
            title("t00", minutes: 99, label: movie),
            title("t01", minutes: 92, label: movie, layout: "b")
        ])
        #expect(result["t00"]?.kind == .movie)
        #expect(result["t00"]?.needsReview == true)
    }

    @Test func sameLengthEpisodesWithDifferentSizesAreNotDuplicates() {
        func sized(_ id: String, _ size: Int64) -> DiscTitle {
            DiscTitle(id: id, duration: 43 * 60, label: series, trackLayout: "a", fileSize: size)
        }
        let different = Classifier.classify(disc: [sized("t00", 7_139_968_176), sized("t01", 6_600_000_000)])
        #expect(different["t01"]?.kind != .duplicate)
        let copy = Classifier.classify(disc: [sized("t00", 7_139_968_176), sized("t01", 7_139_968_176)])
        // Only a guess: classified like the other title, flagged for review.
        #expect(copy["t01"]?.kind == .episode)
        #expect(copy["t01"]?.needsReview == true)
        #expect(copy["t01"]?.reasons.contains { $0.hasPrefix("Possible duplicate") } == true)
        #expect(different["t01"]?.reasons.contains { $0.hasPrefix("Possible duplicate") } != true)
    }

    @Test func duplicateTitle() {
        let result = Classifier.classify(disc: [
            title("t00", minutes: 136, label: movie),
            title("t01", minutes: 136, label: movie)
        ])
        #expect(result["t01"]?.kind == .movie)
        #expect(result["t01"]?.needsReview == true)
        #expect(result["t01"]?.reasons.contains { $0.hasPrefix("Possible duplicate") } == true)
        #expect(result["t00"]?.kind == .movie)
    }

    @Test func episodesWithoutSeasonInLabel() {
        let result = Classifier.classify(disc: [
            title("t00", minutes: 22, label: movie),
            title("t01", minutes: 23, label: movie, layout: "b")
        ])
        #expect(result["t00"]?.kind == .episode)
        #expect(result["t00"]?.needsReview == false)
    }

    @Test func aWrongDuplicateHintCanBeTakenBack() {
        func sized(_ id: String, _ size: Int64) -> DiscTitle {
            DiscTitle(id: id, duration: 44 * 60 + 14, label: series, trackLayout: "a", fileSize: size)
        }
        // Stargate SG-1: every episode is 44:14, sizes 7.79 and 7.80 GB differ by more than 0.1 %.
        let near = Classifier.classify(disc: [sized("t02", 7_800_000_000), sized("t04", 7_790_000_000)])
        #expect(near["t04"]?.possibleDuplicateOf == nil)
        // Byte-equal files are flagged; the hint can be taken back and restores the confidence.
        var copy = Classifier.classify(disc: [sized("t02", 7_800_000_000), sized("t04", 7_800_000_000)])["t04"]!
        #expect(copy.possibleDuplicateOf == "t02")
        #expect(copy.confidence <= 0.5)
        copy.clearPossibleDuplicate()
        #expect(copy.possibleDuplicateOf == nil)
        #expect(copy.confidence > 0.7)
    }
}
