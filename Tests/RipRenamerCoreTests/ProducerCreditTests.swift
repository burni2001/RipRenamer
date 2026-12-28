import Testing
@testable import RipRenamerCore

/// Report 0.3.46, Looking S1 D1: Allan Heinberg wrote E04, but their name also stands in the credits of E03.
@Suite struct ProducerCreditTests {
    // Writers, directors and guest stars as TMDB lists them.
    let credits: [Int: CreditMatcher.Credits] = [
        1: .init(writers: ["Andrew Haigh"], directors: ["Andrew Haigh"],
                 guests: ["O-T Fagbenle", "Ptolemy Slocum", "Andrew Law"]),
        2: .init(writers: ["Andrew Haigh"], directors: ["Andrew Haigh"], guests: ["O-T Fagbenle", "Derek Ray"]),
        3: .init(writers: ["Michael Lannan", "Andrew Haigh"], directors: ["Andrew Haigh"],
                 guests: ["Russell Tovey", "Scott Bakula", "O-T Fagbenle", "TJ Linnard", "Andrew Law"]),
        4: .init(writers: ["Allan Heinberg"], directors: ["Ryan Fleck"],
                 guests: ["Russell Tovey", "Scott Bakula", "O-T Fagbenle", "TJ Linnard", "Ptolemy Slocum", "Honey Mahogany"]),
        5: .init(writers: ["Andrew Haigh"], directors: ["Andrew Haigh"], guests: ["Raúl Castillo"]),
        6: .init(writers: ["J.C. Lee", "Tanya Saracho"], directors: ["Joe Swanberg"],
                 guests: ["Russell Tovey", "Scott Bakula", "O-T Fagbenle", "TJ Linnard", "Ptolemy Slocum", "Andrew Law"]),
        7: .init(writers: ["John Hoffman"], directors: ["Jamie Babbit"],
                 guests: ["Russell Tovey", "Scott Bakula", "O-T Fagbenle", "Ptolemy Slocum", "D'Lo"]),
        8: .init(writers: ["Michael Lannan", "Tanya Saracho"], directors: ["Andrew Haigh", "Reed Morano"],
                 guests: ["Russell Tovey", "Scott Bakula", "O-T Fagbenle", "Ptolemy Slocum", "Andrew Law", "D'Lo"])]

    let fourth = ["Allan Heinberg", "Honey Mahogany", "O-T Fagbenle", "Ptolemy Slocum", "Russell Tovey", "Ryan Fleck",
                  "Scott Bakula"]
    let third = ["Allan Heinberg", "Andrew Law", "D'Lo", "O-T Fagbenle", "TJ Linnard"]

    @Test func writerNameWithoutItsDirectorIsNoProof() {
        #expect(CreditMatcher.uncorroborated(text: third, others: [fourth], credits: credits) == ["allan heinberg"])
        #expect(CreditMatcher.uncorroborated(text: fourth, others: [third], credits: credits).isEmpty)
        // Alone, or next to files that don't show the director either, the name still counts.
        #expect(CreditMatcher.uncorroborated(text: third, others: [], credits: credits).isEmpty)
        #expect(CreditMatcher.uncorroborated(text: third, others: [third], credits: credits).isEmpty)
    }

    @Test func thirdEpisodeFollowsTheDiscOrder() {
        let episodes = (1...8).map { EpisodeInfo(id: $0, season: 1, number: $0, runtime: 28) }
        let texts = ["t01": fourth, "t02": third]
        var images: [String: ImageEvidence.FileEvidence] = [:]
        for (id, text) in texts {
            let ignored = CreditMatcher.uncorroborated(text: text, others: texts.filter { $0.key != id }.map(\.value),
                                                       credits: credits)
            images[id] = CreditMatcher.evidence(CreditMatcher.scores(text: text, credits: credits, ignoring: ignored))
        }
        #expect(images["t02"] == nil)
        let files = (0...3).map { EpisodeFile(id: "t0\($0)", disc: 1, titleIndex: $0, duration: 27.5 * 60) }
        let result = EpisodeAssigner.assign(files: files, season: 1, episodes: episodes, images: images)
        #expect(result["t01"]?.episode?.number == 4)
        #expect(result["t02"]?.episode?.number == 3)
    }
}
