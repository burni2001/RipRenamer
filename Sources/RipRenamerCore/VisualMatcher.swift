import Foundation
#if canImport(Vision)
import Vision

/// Compares video frames with episode stills using the image feature prints of the Vision framework.
public enum VisualMatcher {
    /// For each file: the smallest feature-print distance between any of its frames and each episode still.
    /// Smaller is more similar. Runs on a background thread; can take a few seconds per season.
    public static func distances(frames: [String: [URL]], stills: [Int: URL]) async -> [String: [Int: Double]] {
        await Task.detached(priority: .userInitiated) {
            let stillPrints = stills.compactMapValues { featurePrint($0) }
            var result: [String: [Int: Double]] = [:]
            for (fileID, frameURLs) in frames {
                let framePrints = frameURLs.compactMap { featurePrint($0) }
                guard !framePrints.isEmpty else { continue }
                var row: [Int: Double] = [:]
                for (episodeID, still) in stillPrints {
                    var best = Double.greatestFiniteMagnitude
                    for frame in framePrints {
                        var distance: Float = 0
                        if (try? frame.computeDistance(&distance, to: still)) != nil {
                            best = min(best, Double(distance))
                        }
                    }
                    if best < .greatestFiniteMagnitude { row[episodeID] = best }
                }
                result[fileID] = row
            }
            return result
        }.value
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
