import Foundation
import Testing
@testable import RipRenamerCore

private struct LookupDatabase: SeriesDatabase {
    var byID: [Int: SeriesCandidate] = [:]
    var bySlug: [String: SeriesCandidate] = [:]
    var results: [String: [SeriesCandidate]] = [:]

    func searchSeries(query: String, year: Int?) async throws -> [SeriesCandidate] {
        results["\(query)|\(year.map(String.init) ?? "-")"] ?? []
    }
    func episodes(seriesID: Int, order: EpisodeOrder, language: String) async throws -> [EpisodeInfo] { [] }
    func series(id: Int) async throws -> SeriesCandidate? { byID[id] }
    func series(slug: String) async throws -> SeriesCandidate? { bySlug[slug] }
}

@Suite struct SeriesReferenceTests {
    @Test func digitsAreAnID() {
        #expect(SeriesReference.parse("81189") == .id(81189))
        #expect(SeriesReference.parse("  81189 \n") == .id(81189))
    }

    @Test func linksGiveIDOrSlug() {
        #expect(SeriesReference.parse("https://thetvdb.com/dereferrer/series/78804") == .id(78804))
        #expect(SeriesReference.parse("https://thetvdb.com/?tab=series&id=78804&lid=7") == .id(78804))
        #expect(SeriesReference.parse("https://www.thetvdb.com/series/doctor-who") == .slug("doctor-who"))
        #expect(SeriesReference.parse("thetvdb.com/series/Doctor-Who-2005/allseasons/official") == .slug("doctor-who-2005"))
        #expect(SeriesReference.parse("https://thetvdb.com/series/78804") == .id(78804))
    }

    @Test func otherTextIsAName() {
        #expect(SeriesReference.parse("Doctor Who (2005)") == .name("Doctor Who (2005)"))
        #expect(SeriesReference.parse("Babylon 5") == .name("Babylon 5"))
        #expect(SeriesReference.parse("https://example.com/series/7") == .name("https://example.com/series/7"))
        #expect(SeriesReference.parse("   ") == nil)
    }
}

@Suite struct SeriesLookupTests {
    private let who = SeriesCandidate(id: 78804, name: "Doctor Who", year: 2005)

    @Test func idLoadsOneSeries() async throws {
        let database = LookupDatabase(byID: [78804: who])
        let found = try await SeriesLookup.candidates(for: "78804", database: database)
        #expect(found.map(\.id) == [78804])
        #expect(try await SeriesLookup.candidates(for: "1", database: database).isEmpty)
    }

    @Test func slugLinkLoadsOneSeries() async throws {
        let database = LookupDatabase(bySlug: ["doctor-who": who])
        let found = try await SeriesLookup.candidates(for: "https://thetvdb.com/series/doctor-who", database: database)
        #expect(found.map(\.id) == [78804])
    }

    @Test func nameSearchesWithTheYearInIt() async throws {
        let database = LookupDatabase(results: ["Doctor Who|2005": [who]])
        let found = try await SeriesLookup.candidates(for: "Doctor Who (2005)", database: database)
        #expect(found.map(\.id) == [78804])
        #expect(try await SeriesLookup.candidates(for: "", database: database).isEmpty)
    }
}

@Suite struct SeriesKeyTests {
    @Test func discsAndSeasonsOfOneSeriesShareAKey() {
        let names = ["Doctor Who", "DOCTOR_WHO", "Doctor Who - Disc 2", "Doctor Who S4D1", "Doctor Who S4D2",
                     "Doctor Who Staffel 4 DVD 2", "Doctor Who BD1", "Doctor Who Blu-ray Disc 2", "doctor-who season 4 disc 1",
                     "Doctor Who D2"]
        for name in names { #expect(SeriesKey.make(name) == "doctor who", "\(name)") }
    }

    @Test func titleNumbersAndYearsStay() {
        #expect(SeriesKey.make("Babylon 5 Season 2 Disc 1") == "babylon 5")
        #expect(SeriesKey.make("Doctor Who (2005) S1D2") == "doctor who 2005")
        #expect(SeriesKey.make("Verrückt nach Clara") == SeriesKey.make("Verrueckt nach Clara".replacingOccurrences(of: "ue", with: "u")))
        #expect(SeriesKey.make("Disc 1") == "disc 1")
    }
}
