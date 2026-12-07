import Foundation
#if canImport(Vision)
import Vision

/// Reads on-screen text (credits) from frames with the text recognition of the Vision framework.
public enum CreditReader {
    /// All distinct text lines found in the frames. Runs on all cores.
    public static func lines(in frames: [URL]) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let box = Box()
            DispatchQueue.concurrentPerform(iterations: frames.count) { index in
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                let handler = VNImageRequestHandler(url: frames[index], options: [:])
                guard (try? handler.perform([request])) != nil else { return }
                let found = (request.results ?? []).compactMap { $0.topCandidates(1).first }
                    .filter { $0.confidence >= 0.4 }.map(\.string)
                guard !found.isEmpty else { return }
                box.lock.lock()
                box.lines.formUnion(found)
                box.lock.unlock()
            }
            return box.lines.sorted()
        }.value
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var lines = Set<String>()
    }
}
#endif
