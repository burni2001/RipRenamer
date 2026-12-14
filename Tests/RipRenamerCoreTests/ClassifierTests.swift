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
}
