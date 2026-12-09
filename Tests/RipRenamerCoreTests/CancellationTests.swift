import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct CancellationTests {
    @Test func cancellingStopsTheProcess() async throws {
        let start = ContinuousClock.now
        let task = Task { try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"]) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func aCancelledTaskDoesNotStartTheProcess() async {
        let task = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return (try? await ProcessRunner.run(URL(fileURLWithPath: "/bin/echo"), arguments: ["hi"])) != nil
        }
        #expect(await task.value == false)
    }

    @Test func finishedRunStillReturnsOutput() async throws {
        let data = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/echo"), arguments: ["hi"])
        #expect(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "hi")
    }

    @Test func cancelledFrameExtractionLeavesNoDoneMarker() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cancel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        // A "ffmpeg" that never finishes: the extractor must not mark the half result as complete.
        let script = folder.appendingPathComponent("fake-ffmpeg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "#!/bin/sh\nsleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let video = folder.appendingPathComponent("v.mkv")
        try Data([0]).write(to: video)
        let extractor = FrameExtractor(ffmpeg: script, cacheFolder: folder.appendingPathComponent("cache"))
        let task = Task { await extractor.keyframes(for: video, duration: 3000) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        _ = await task.value
        let marker = folder.appendingPathComponent("cache/\(FrameExtractor.cacheKey(for: video))-k/.done")
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
}
