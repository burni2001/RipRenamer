import Foundation

/// Many shows (Adventure Time, Scrubs, …) show the episode title on screen. If a line read from the opening
/// matches the title of exactly one candidate episode, that is strong evidence.
public enum TitleMatcher {
    /// Episode IDs whose title appears in the text.
    public static func matches(text: [String], titles: [Int: String]) -> Set<Int> {
        let lines = text.map(CreditMatcher.normalize).filter { !$0.isEmpty }
        let haystack = " " + lines.joined(separator: " ") + " "
        var found = Set<Int>()
        for (id, title) in titles {
            let key = CreditMatcher.normalize(title)
            let words = key.split(separator: " ")
            // Short single words turn up everywhere.
            guard key.count >= 6 || words.count >= 2, key.count >= 5 else { continue }
            if haystack.contains(" " + key + " ") { found.insert(id); continue }
            let allowed = max(1, key.count / 8)
            if lines.contains(where: { abs($0.count - key.count) <= allowed && distance($0, key) <= allowed }) { found.insert(id) }
        }
        return found
    }

    /// Decisive evidence when exactly one title is found; nil otherwise.
    public static func evidence(text: [String], titles: [Int: String]) -> ImageEvidence.FileEvidence? {
        let found = matches(text: text, titles: titles)
        guard found.count == 1, let id = found.first else { return nil }
        var similarity = titles.mapValues { _ in 0.0 }
        similarity[id] = 1
        return ImageEvidence.FileEvidence(similarity: similarity, strength: 0.9)
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var previous = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...max(b.count, 1) where !b.isEmpty {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}
