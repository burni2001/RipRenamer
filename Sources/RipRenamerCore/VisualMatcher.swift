import Foundation
#if canImport(Vision)
import Vision

/// Compares video frames with episode stills using the image feature prints of the Vision framework.
public enum VisualMatcher {
    /// For each episode still: the frame of the file that looks most like it, and how close it is
    /// (feature-print distance, smaller is more similar). Frames are compared on all cores.
    public static func bestMatches(frames: [URL], stills: [Int: URL]) async -> [Int: FrameMatch] {
        await Task.detached(priority: .userInitiated) {
            let stillPrints = stills.compactMapValues { featurePrint($0) }
            guard !stillPrints.isEmpty, !frames.isEmpty else { return [:] }
            let box = Box()
            DispatchQueue.concurrentPerform(iterations: frames.count) { index in
                guard let framePrint = featurePrint(frames[index]) else { return }
                var local: [Int: Double] = [:]
                for (episodeID, still) in stillPrints {
                    var distance: Float = 0
                    if (try? framePrint.computeDistance(&distance, to: still)) != nil { local[episodeID] = Double(distance) }
                }
                box.lock.lock()
                for (episodeID, distance) in local where distance < (box.best[episodeID]?.distance ?? .infinity) {
                    box.best[episodeID] = FrameMatch(distance: distance, frame: frames[index])
                }
                box.lock.unlock()
            }
            return box.best
        }.value
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var best: [Int: FrameMatch] = [:]
    }

    static func featurePrint(_ url: URL) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(url: url, options: [:])
        do {
            try handler.perform([request])
            return request.results?.first
        } catch {
            return nil
        }
    }
}
#endif

/// The frame of a file closest to one episode still.
public struct FrameMatch: Sendable, Equatable {
    public var distance: Double
    public var frame: URL

    public init(distance: Double, frame: URL) {
        self.distance = distance
        self.frame = frame
    }
}

/// Turns raw distances into 0...1 similarities per file, plus how clearly the best still wins.
public enum ImageEvidence {
    public struct FileEvidence: Sendable, Equatable {
        /// Episode ID → 0...1, 1 = the closest still for this file.
        public var similarity: [Int: Double]
        /// 0...1: gap between the best and second-best still, relative to the spread. High = clear winner.
        public var strength: Double
    }

    public static func evaluate(_ distances: [String: [Int: Double]]) -> [String: FileEvidence] {
        distances.compactMapValues { row in
            guard row.count >= 2, let low = row.values.min(), let high = row.values.max(), high > low else { return nil }
            let similarity = row.mapValues { (high - $0) / (high - low) }
            let sorted = row.values.sorted()
            let strength = min(1, (sorted[1] - sorted[0]) / (high - low) * 3)
            return FileEvidence(similarity: similarity, strength: strength)
        }
    }
}
