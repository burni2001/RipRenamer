import Foundation

public enum MediaKind: String, Sendable, Equatable, CaseIterable {
    case movie = "Movie"
    case episode = "Episode"
    case playAll = "Play All"
    case duplicate = "Duplicate"
    case extra = "Extra"
    case unknown = "Unknown"
}

public struct Classification: Sendable, Equatable {
    public var kind: MediaKind
    /// 0...1. Below `Classifier.askThreshold` the app asks instead of guessing.
    public var confidence: Double
    public var reasons: [String]
    /// The confidence before the "possible duplicate" cap, to restore it when the hint turns out wrong.
    public var confidenceBeforeDuplicateCap: Double?

    public static let possibleDuplicatePrefix = "Possible duplicate: same length and tracks as "

    /// The title this one may duplicate, when the classifier flagged it.
    public var possibleDuplicateOf: String? {
        reasons.first { $0.hasPrefix(Classification.possibleDuplicatePrefix) }
            .map { String($0.dropFirst(Classification.possibleDuplicatePrefix.count)) }
    }

    /// Takes the hint back and restores the confidence.
    public mutating func clearPossibleDuplicate() {
        reasons.removeAll { $0.hasPrefix(Classification.possibleDuplicatePrefix) }
        if let before = confidenceBeforeDuplicateCap { confidence = before }
        confidenceBeforeDuplicateCap = nil
    }

    public init(kind: MediaKind, confidence: Double, reasons: [String]) {
        self.kind = kind
        self.confidence = confidence
        self.reasons = reasons
    }

    public var needsReview: Bool { confidence < Classifier.askThreshold }
}

/// One title of a disc as the classifier sees it.
public struct DiscTitle: Sendable, Equatable {
    public var id: String
    public var duration: TimeInterval
    public var label: DiscLabel
    /// Short fingerprint of the track layout, used to spot duplicates.
    public var trackLayout: String
    /// File size in bytes. Episodes of one show often share length and layout; real copies share the size too.
    public var fileSize: Int64?

    public init(id: String, duration: TimeInterval, label: DiscLabel, trackLayout: String = "",
                fileSize: Int64? = nil) {
        self.id = id
        self.duration = duration
        self.label = label
        self.trackLayout = trackLayout
        self.fileSize = fileSize
    }

    /// False when both sizes are known and differ by more than 0.1 %: then the titles hold different video.
    func similarSize(to other: DiscTitle) -> Bool {
        guard let a = fileSize, let b = other.fileSize, max(a, b) > 0 else { return true }
        return Double(abs(a - b)) / Double(max(a, b)) <= 0.001
    }
}

/// Decides movie vs. episode from durations and the disc label.
/// All titles of one disc are classified together, because a title only makes sense next to its siblings.
public enum Classifier {
    public static let askThreshold = 0.7

    public static let extraMaxMinutes: Double = 15
    public static let episodeMaxMinutes: Double = 70
    public static let movieMinMinutes: Double = 70

    public static func classify(disc titles: [DiscTitle]) -> [String: Classification] {
        var result: [String: Classification] = [:]

        let minutes: [String: Double] = Dictionary(uniqueKeysWithValues: titles.map { ($0.id, $0.duration / 60) })
        let seriesLabel = titles.contains { $0.label.looksLikeSeries }

        // Duplicates: same length (within 1 s), same track layout and about the same size as an earlier title.
        // A guess only: such a title is classified like any other and flagged for review.
        var duplicates = Set<String>()
        var duplicateOf: [String: String] = [:]
        let sorted = titles.sorted { ($0.label.titleIndex ?? 0, $0.id) < ($1.label.titleIndex ?? 0, $1.id) }
        for (index, title) in sorted.enumerated() {
            for earlier in sorted[..<index] where !duplicates.contains(earlier.id) {
                if abs(earlier.duration - title.duration) <= 1, earlier.trackLayout == title.trackLayout,
                   earlier.similarSize(to: title) {
                    duplicates.insert(title.id)
                    duplicateOf[title.id] = earlier.id
                    break
                }
            }
        }

        // A title as long as all the episode-length ones together plays them all. It then proves that look-alikes
        // among them are different episodes: without them the sum would not fit.
        let allEpisodeSized = titles.filter { isEpisodeSized(minutes[$0.id]!) }
        if titles.contains(where: { minutes[$0.id]! >= movieMinMinutes && isSum($0, of: allEpisodeSized) }) {
            for title in allEpisodeSized {
                duplicates.remove(title.id)
                duplicateOf[title.id] = nil
            }
        }

        let unique = titles.filter { !duplicates.contains($0.id) }
        let episodeSized = unique.filter { isEpisodeSized(minutes[$0.id]!) }
        let longTitles = unique.filter { minutes[$0.id]! >= movieMinMinutes }

        for title in titles {
            let length = minutes[title.id]!
            let lengthText = formatMinutes(length)

            if length < extraMaxMinutes {
                result[title.id] = Classification(
                    kind: .extra, confidence: 0.85,
                    reasons: ["\(lengthText) is too short for an episode or movie"])
                continue
            }

            if isEpisodeSized(length) {
                if seriesLabel {
                    result[title.id] = Classification(
                        kind: .episode, confidence: 0.9,
                        reasons: ["\(lengthText) fits an episode", "Disc label names a season"])
                } else if episodeSized.count >= 2 {
                    result[title.id] = Classification(
                        kind: .episode, confidence: 0.75,
                        reasons: ["\(lengthText) fits an episode",
                                  "\(episodeSized.count) episode-length titles on this disc"])
                } else {
                    result[title.id] = Classification(
                        kind: .unknown, confidence: 0.4,
                        reasons: ["\(lengthText): short movie, special or single episode?"])
                }
                continue
            }

            // Long title: a movie, a play-all of the episodes, a special or a double episode.
            if isSum(title, of: episodeSized) {
                result[title.id] = Classification(
                    kind: .playAll, confidence: 0.9,
                    reasons: ["\(lengthText) equals the sum of the \(episodeSized.count) episode titles"])
                continue
            }

            if seriesLabel {
                result[title.id] = Classification(
                    kind: .unknown, confidence: 0.4,
                    reasons: ["\(lengthText) on a series disc: special, double episode or play-all?"])
            } else if longTitles.count == 1 {
                result[title.id] = Classification(
                    kind: .movie, confidence: 0.9,
                    reasons: ["Only long title on the disc (\(lengthText))"])
            } else {
                result[title.id] = Classification(
                    kind: .movie, confidence: 0.6,
                    reasons: ["\(lengthText) fits a movie",
                              "\(longTitles.count) long titles on this disc: cuts or versions?"])
            }
        }
        for (id, earlier) in duplicateOf {
            guard var classification = result[id] else { continue }
            classification.confidenceBeforeDuplicateCap = classification.confidence
            classification.confidence = min(classification.confidence, 0.5)
            classification.reasons.append(Classification.possibleDuplicatePrefix + earlier)
            result[id] = classification
        }
        return result
    }

    /// Whether `title` is as long as the two or more `parts` together (within 3 %).
    static func isSum(_ title: DiscTitle, of parts: [DiscTitle]) -> Bool {
        let total = parts.reduce(0) { $0 + $1.duration }
        return parts.count >= 2 && total > 0 && abs(title.duration - total) / total <= 0.03
    }

    static func isEpisodeSized(_ minutes: Double) -> Bool {
        minutes >= extraMaxMinutes && minutes < episodeMaxMinutes
    }

    static func formatMinutes(_ minutes: Double) -> String {
        "\(Int(minutes.rounded())) min"
    }
}
