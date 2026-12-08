import Foundation
#if canImport(Vision)
import Vision

/// Compares video frames with episode stills using the image feature prints of the Vision framework.
public enum VisualMatcher {
    /// For each episode (one or more stills): the frame of the file that looks most like it, and how close it is
    /// (feature-print distance, smaller is more similar). Frames are compared on all cores.
    public static func bestMatches(frames: [URL], stills: [Int: [URL]]) async -> [Int: FrameMatch] {
        await Task.detached(priority: .userInitiated) {
            let stillPrints = stills.flatMap { id, urls in urls.compactMap { featurePrint($0) }.map { (id, $0) } }
            guard !stillPrints.isEmpty, !frames.isEmpty else { return [:] }
            let box = Box()
            DispatchQueue.concurrentPerform(iterations: frames.count) { index in
                guard let framePrint = featurePrint(frames[index]) else { return }
                var local: [Int: Double] = [:]
                for (episodeID, still) in stillPrints {
                    var distance: Float = 0
                    if (try? framePrint.computeDistance(&distance, to: still)) != nil {
                        local[episodeID] = min(local[episodeID] ?? .infinity, Double(distance))
                    }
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
        /// Episodes the credits could not tell apart (the two parts of a story). Frames may settle them.
        public var tied: Set<Int>

        public init(similarity: [Int: Double], strength: Double, tied: Set<Int> = []) {
            self.similarity = similarity
            self.strength = strength
            self.tied = tied
        }
    }

    /// Settles a tie between episodes the credits could not separate, using the raw frame distances to their
    /// stills (smaller = closer). Returns the new similarities for the tied episodes (best 1, the others 0.5),
    /// or nil when the closest still is not clearly closer than the next one.
    public static func resolveTie(tied: Set<Int>, distances: [Int: Double], minGap: Double = 0.1) -> [Int: Double]? {
        let rows = distances.filter { tied.contains($0.key) }.sorted { $0.value < $1.value }
        guard rows.count >= 2, let best = rows.first, rows[1].value > 0 else { return nil }
        guard (rows[1].value - best.value) / rows[1].value >= minGap else { return nil }
        return Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.key, $0 == 0 ? 1.0 : 0.5) })
    }

    /// A still that looks similar to every file (a dark or generic picture) says nothing about any of them.
    /// With three or more files, each still's average distance is subtracted before comparing.
    public static func evaluate(_ distances: [String: [Int: Double]]) -> [String: FileEvidence] {
        var means: [Int: Double] = [:]
        if distances.count >= 3 {
            var sums: [Int: (total: Double, count: Int)] = [:]
            for row in distances.values {
                for (id, distance) in row { sums[id, default: (0, 0)].total += distance; sums[id, default: (0, 0)].count += 1 }
            }
            means = sums.mapValues { $0.total / Double($0.count) }
        }
        return distances.compactMapValues { row in
            let row = row.reduce(into: [Int: Double]()) { $0[$1.key] = $1.value - (means[$1.key] ?? 0) }
            guard row.count >= 2, let low = row.values.min(), let high = row.values.max(), high > low else { return nil }
            let similarity = row.mapValues { (high - $0) / (high - low) }
            let sorted = row.values.sorted()
            let strength = min(1, (sorted[1] - sorted[0]) / (high - low) * 3)
            return FileEvidence(similarity: similarity, strength: strength)
        }
    }
}
