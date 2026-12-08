import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct TransferProgressTests {
    @Test func speedAndRemainingTime() {
        var meter = ThroughputMeter(window: 10)
        for second in 0...4 { meter.add(bytesDone: Int64(second) * 100, at: Double(second)) }
        #expect(meter.bytesPerSecond == 100)
        // 600 of 1000 bytes done after 4 s at 100 B/s: 4 s left once enough was measured
        #expect(meter.remaining(bytesDone: 600, bytesTotal: 1000, at: 4) == 4)
    }

    @Test func noEstimateBeforeThreeSeconds() {
        var meter = ThroughputMeter()
        meter.add(bytesDone: 0, at: 0)
        meter.add(bytesDone: 100, at: 2)
        #expect(meter.remaining(bytesDone: 100, bytesTotal: 1000, at: 2) == nil)
    }

    @Test func slidingWindowForgetsOldSamples() {
        var meter = ThroughputMeter(window: 10)
        meter.add(bytesDone: 0, at: 0)
        meter.add(bytesDone: 1000, at: 5)      // fast start
        meter.add(bytesDone: 1100, at: 20)     // then slow: only the last 10 s count
        meter.add(bytesDone: 1200, at: 25)
        #expect(meter.bytesPerSecond == 20)    // (1200 - 1100) / (25 - 20)
    }

    @Test func zeroSpeedHasNoEstimate() {
        var meter = ThroughputMeter()
        meter.add(bytesDone: 50, at: 0)
        meter.add(bytesDone: 50, at: 5)
        #expect(meter.remaining(bytesDone: 50, bytesTotal: 100, at: 5) == nil)
    }

    @Test func descriptionRoundsToSecondsMinutesHours() {
        #expect(ThroughputMeter.describe(0.2) == "about 1 s left")
        #expect(ThroughputMeter.describe(45) == "about 45 s left")
        #expect(ThroughputMeter.describe(250) == "about 4 min left")
        #expect(ThroughputMeter.describe(3900) == "about 1 h 5 min left")
    }

    @Test func totalWorkCountsCopyAndVerify() throws {
        let tracker = Renamer.makeTracker([], fileManager: .default, cancel: nil, report: nil)
        #expect(tracker.total == 0 && tracker.fileCount == 0)
        var counted = Renamer.ProgressTracker(total: 200, report: nil, fileCount: 1)
        try counted.add(100, file: "a")
        try counted.add(100, file: "a")
        #expect(counted.done == 200)
    }

    @Test func reportsAreThrottledButTheEndIsAlwaysReported() throws {
        final class Box: @unchecked Sendable { var reports: [TransferProgress] = [] }
        let box = Box()
        var tracker = Renamer.ProgressTracker(total: 1000, report: { box.reports.append($0) }, fileCount: 1)
        for _ in 0..<10 { try tracker.add(100, file: "a") }   // fast loop: far inside one 0.25 s interval
        #expect(box.reports.count <= 2)
        #expect(box.reports.last?.bytesDone == 1000)
    }

    @Test func cancelledTokenStopsTheTracker() {
        let token = CancelToken()
        var tracker = Renamer.ProgressTracker(total: 100, report: nil, cancel: token)
        token.cancel()
        #expect(throws: Renamer.CancelledTransfer.self) { try tracker.add(10, file: "a") }
    }

    @Test func cancelledCopyRemovesThePartialFileAndKeepsTheSource() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rr-cancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.mkv")
        try Data(repeating: 1, count: 1000).write(to: source)
        let target = dir.appendingPathComponent("b.mkv")
        let token = CancelToken()
        token.cancel()
        var tracker = Renamer.ProgressTracker(total: 2000, report: nil, cancel: token)
        #expect(throws: Renamer.CancelledTransfer.self) {
            try Renamer.transfer(from: source, to: target, fileManager: .default, forceCopy: true, tracker: &tracker)
        }
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(!FileManager.default.fileExists(atPath: target.path + ".partial"))
    }
}

@Suite struct InterruptedRunTests {
    private func makeRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rr-int-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func finishedRunIsNotInterrupted() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("a.mkv")
        try Data(repeating: 1, count: 100).write(to: source)
        let renamer = Renamer(journalFolder: root.appendingPathComponent("j"))
        try renamer.apply([RenameOperation(source: source, destination: root.appendingPathComponent("b.mkv"))])
        #expect(renamer.interruptedRuns().isEmpty)
    }

    @Test func runLeftInProgressIsFoundAndItsPartialFilesToo() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let renamer = Renamer(journalFolder: root.appendingPathComponent("j"))
        let operation = RenameOperation(source: root.appendingPathComponent("a.mkv"),
                                        destination: root.appendingPathComponent("b.mkv"))
        // What a crash leaves behind: a journal that still says "in progress" and a half copy.
        try renamer.save(RenameJournal(planned: [operation], inProgress: true))
        try Data(repeating: 1, count: 10).write(to: root.appendingPathComponent("b.mkv.partial"))
        let runs = renamer.interruptedRuns()
        #expect(runs.count == 1)
        #expect(Renamer.partialFiles(of: runs[0]).map(\.lastPathComponent) == ["b.mkv.partial"])
        try renamer.markHandled(runs[0])
        #expect(renamer.interruptedRuns().isEmpty)
    }

    @Test func oldJournalsWithoutTheMarkerAreIgnored() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let renamer = Renamer(journalFolder: root.appendingPathComponent("j"))
        try renamer.save(RenameJournal())
        #expect(renamer.interruptedRuns().isEmpty)
    }
}
