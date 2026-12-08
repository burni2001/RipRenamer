import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct TableSortingTests {
    private struct Row { var name: String; var confidence: Double?; var video: String? }

    private func sort(_ rows: [Row], ascending: Bool = true, by key: @escaping (Row) -> [SortValue]) -> [String] {
        TableSorting.sorted(rows, ascending: ascending, key: key, fileName: \.name).map(\.name)
    }

    @Test func fileNamesSortNaturally() {
        let rows = ["t10.mkv", "t2.mkv", "t1.mkv"].map { Row(name: $0, confidence: nil, video: nil) }
        #expect(sort(rows) { [.text($0.name)] } == ["t1.mkv", "t2.mkv", "t10.mkv"])
        #expect(sort(rows, ascending: false) { [.text($0.name)] } == ["t10.mkv", "t2.mkv", "t1.mkv"])
    }

    @Test func missingConfidenceGoesLastInBothDirections() {
        let rows = [Row(name: "a", confidence: nil, video: nil), Row(name: "b", confidence: 0.9, video: nil),
                    Row(name: "c", confidence: 0.4, video: nil)]
        #expect(sort(rows) { [.number($0.confidence)] } == ["c", "b", "a"])
        #expect(sort(rows, ascending: false) { [.number($0.confidence)] } == ["b", "c", "a"])
    }

    @Test func emptyTextGoesLast() {
        let rows = [Row(name: "a", confidence: nil, video: ""), Row(name: "b", confidence: nil, video: "x")]
        #expect(sort(rows) { [.text($0.video)] } == ["b", "a"])
        #expect(sort(rows, ascending: false) { [.text($0.video)] } == ["b", "a"])
    }

    @Test func tiesFallBackToFileName() {
        let rows = [Row(name: "b2", confidence: 0.5, video: nil), Row(name: "b10", confidence: 0.5, video: nil),
                    Row(name: "a", confidence: 0.5, video: nil)]
        #expect(sort(rows, ascending: false) { [.number($0.confidence)] } == ["a", "b2", "b10"])
    }

    @Test func resolutionIsNumericThenCodec() {
        let rows = [Row(name: "a", confidence: nil, video: "1080p HEVC"), Row(name: "b", confidence: nil, video: "480p AVC"),
                    Row(name: "c", confidence: nil, video: "1080p AVC")]
        let key: (Row) -> [SortValue] = {
            [.number(TableSorting.resolutionNumber($0.video)), .text($0.video)]
        }
        #expect(sort(rows, by: key) == ["b", "c", "a"])
    }

    @Test func sortJSONRoundTrip() throws {
        let sort = TableSort(column: .confidence, ascending: false)
        let data = try JSONEncoder().encode(sort)
        #expect(try JSONDecoder().decode(TableSort.self, from: data) == sort)
    }
}
