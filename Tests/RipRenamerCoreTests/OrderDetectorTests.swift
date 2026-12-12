import Testing
@testable import RipRenamerCore

@Suite struct OrderDetectorTests {
    // Episode 10 is number 2 in the DVD order and number 6 in the aired order.
    let aired = [EpisodeInfo(id: 10, season: 2, number: 6), EpisodeInfo(id: 11, season: 2, number: 7),
                 EpisodeInfo(id: 12, season: 2, number: 1)]
    let dvd = [EpisodeInfo(id: 10, season: 2, number: 2), EpisodeInfo(id: 11, season: 2, number: 3),
               EpisodeInfo(id: 12, season: 2, number: 1)]

    func probe(_ number: Int, points id: Int) -> OrderDetector.Probe {
        OrderDetector.Probe(season: 2, episode: number,
                            evidence: ImageEvidence.FileEvidence(similarity: [id: 1, 99: 0.1], strength: 0.9))
    }

    @Test func detectsDVDOrder() {
        let result = OrderDetector.detect(probes: [probe(2, points: 10), probe(3, points: 11)], aired: aired, dvd: dvd)
        #expect(result == .dvd)
    }

    @Test func detectsAiredOrder() {
        let result = OrderDetector.detect(probes: [probe(6, points: 10), probe(7, points: 11)], aired: aired, dvd: dvd)
        #expect(result == .aired)
    }

    @Test func oneFileIsNotEnoughAndSharedNumbersSayNothing() {
        #expect(OrderDetector.detect(probes: [probe(2, points: 10)], aired: aired, dvd: dvd) == nil)
        #expect(OrderDetector.detect(probes: [probe(1, points: 12), probe(1, points: 12)], aired: aired, dvd: dvd) == nil)
    }

    @Test func numberingDifference() {
        #expect(OrderDetector.numberingDiffers(aired: aired, dvd: dvd, season: 2))
        #expect(!OrderDetector.numberingDiffers(aired: aired, dvd: aired, season: 2))
    }

    @Test func laterSpecialsAppendedToTheDVDSeasonDoNotChangeTheNumbering() {
        let airedSeason = (1...6).map { EpisodeInfo(id: $0, season: 13, number: $0, name: "E\($0)") }
        let dvdSeason = airedSeason + (7...9).map { EpisodeInfo(id: $0, season: 13, number: $0, name: "S\($0)") }
        #expect(!OrderDetector.numberingDiffers(aired: airedSeason, dvd: dvdSeason, season: 13))
        #expect(OrderDetector.differingCode(of: airedSeason[2], in: dvdSeason) == nil)
        // A moved episode, or one the other order lacks, does differ.
        let moved = airedSeason.map { var e = $0; if e.id == 3 { e.number = 4 }; return e }
        #expect(OrderDetector.numberingDiffers(aired: airedSeason, dvd: moved, season: 13))
        #expect(OrderDetector.differingCode(of: airedSeason[2], in: moved) == moved[2].code)
        #expect(OrderDetector.differingCode(of: airedSeason[2], in: [moved[0]]) == "none")
    }
}
