import Foundation

/// Disc names like "Doctor Who - Aus der Zeit gefallen" hold the series and, after the dash, the title of
/// the episode or special on the disc.
public enum TitleHint {
    /// Series part and hint, split at the first " - ". Nil when there is no dash or one side is empty.
    public static func split(_ title: String) -> (series: String, hint: String)? {
        guard let range = title.range(of: " - ") else { return nil }
        let series = title[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let hint = title[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !series.isEmpty, !hint.isEmpty else { return nil }
        return (series, hint)
    }

    /// Tries the words as one title, then every shorter run of consecutive words, longest first.
    /// Words that match no title are ignored.
    public static func resolve(words: [String], in lists: [[EpisodeInfo]]) -> EpisodeInfo? {
        guard !words.isEmpty else { return nil }
        for length in stride(from: words.count, through: 1, by: -1) {
            for start in 0...(words.count - length) {
                if let found = find(words[start..<(start + length)].joined(separator: " "), in: lists) { return found }
            }
        }
        return nil
    }

    /// The episode whose title in any of the given lists (e.g. German and English) matches the hint,
    /// ignoring case, accents and punctuation, and allowing a small spelling difference.
    /// Nil when nothing matches or two different episodes match equally well.
    public static func find(_ hint: String, in lists: [[EpisodeInfo]]) -> EpisodeInfo? {
        let key = CreditMatcher.normalize(hint)
        guard key.count >= 4 else { return nil }
        var best: (episode: EpisodeInfo, distance: Int)?
        var ambiguous = false
        for episode in lists.flatMap({ $0 }) {
            guard let name = episode.name, !name.isEmpty else { continue }
            let candidate = CreditMatcher.normalize(name)
            let allowed = max(1, key.count / 8)
            guard abs(candidate.count - key.count) <= allowed else { continue }
            let distance = TitleMatcher.distance(candidate, key)
            guard distance <= allowed else { continue }
            if let current = best {
                if current.episode.id == episode.id { best = (episode, min(distance, current.distance)); continue }
                if distance < current.distance { best = (episode, distance); ambiguous = false }
                else if distance == current.distance { ambiguous = true }
            } else {
                best = (episode, distance)
            }
        }
        return ambiguous ? nil : best?.episode
    }
}
