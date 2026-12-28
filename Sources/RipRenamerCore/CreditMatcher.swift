import Foundation

/// Finds the episode whose writer, director and guest cast appear in the text read from the video
/// (e.g. "Written by Russell T Davies", "Directed by Euros Lyn", the cast in the end credits).
public enum CreditMatcher {
    public struct Credits: Sendable, Equatable {
        public var writers: [String]
        public var directors: [String]
        public var guests: [String]

        public init(writers: [String] = [], directors: [String] = [], guests: [String] = []) {
            self.writers = writers
            self.directors = directors
            self.guests = guests
        }
    }

    /// Points per episode for the names found in the text. A name shared by several candidate
    /// episodes (the show runner, a two-part story's director) counts only a share of its points.
    /// `ignoring`: normalized names to leave out, e.g. regulars that appear in the credits of most files.
    public static func scores(text: [String], credits: [Int: Credits], ignoring: Set<String> = []) -> [Int: Double] {
        let haystack = " " + text.map(normalize).joined(separator: " ") + " "
        var weighted: [Int: [(name: String, weight: Double)]] = [:]
        var episodesPerName: [String: Int] = [:]
        for (id, credit) in credits {
            var names: [String: Double] = [:]
            for name in credit.guests { names[normalize(name)] = 1 }
            for name in credit.writers + credit.directors { names[normalize(name)] = 2 }
            let usable = names.filter { $0.key.split(separator: " ").count >= 2 && !ignoring.contains($0.key) }
            weighted[id] = usable.map { ($0.key, $0.value) }
            for name in usable.keys { episodesPerName[name, default: 0] += 1 }
        }
        var result: [Int: Double] = [:]
        // A name in many of the candidates' credits (the lead actors, the show runner) hardly tells them apart.
        let total = Double(max(weighted.count, 1))
        for (id, names) in weighted {
            var score = 0.0
            for (name, weight) in names where haystack.contains(" " + name + " ") {
                let count = Double(episodesPerName[name] ?? 1)
                let common = weighted.count >= 6 && count >= 3 && count / total >= 0.3
                score += weight / count * (common ? 0.1 : 1)
            }
            result[id] = score
        }
        return result
    }

    /// The credited names (as TMDB spells them) that appear in the text.
    public static func foundNames(text: [String], credits: [Int: Credits]) -> [String] {
        let haystack = " " + text.map(normalize).joined(separator: " ") + " "
        let all = Set(credits.values.flatMap { $0.writers + $0.directors + $0.guests })
        return all.filter { name in
            let key = normalize(name)
            return key.split(separator: " ").count >= 2 && haystack.contains(" " + key + " ")
        }.sorted()
    }

    /// Names read in the credits of many files (producers, regular cast) say nothing about the episode,
    /// even when TMDB lists them for only a few episodes. Returns the normalized names found in at least
    /// three files and in at least 40 % of them.
    public static func regulars(texts: [[String]], credits: [Int: Credits]) -> Set<String> {
        guard texts.count >= 3 else { return [] }
        var counts: [String: Int] = [:]
        for text in texts {
            for name in Set(foundNames(text: text, credits: credits).map(normalize)) { counts[name, default: 0] += 1 }
        }
        // How many candidate episodes credit each name: a name read in more files than that can't be episode-specific.
        var credited: [String: Int] = [:]
        for credit in credits.values {
            for name in Set((credit.writers + credit.directors + credit.guests).map(normalize)) { credited[name, default: 0] += 1 }
        }
        let needed = max(3, Int((Double(texts.count) * 0.4).rounded(.up)))
        return Set(counts.filter { name, files in
            files >= needed || (files >= 3 && files > (credited[name] ?? 0) + 1)
        }.keys)
    }

    /// Writers or directors that prove nothing in this file: a producer who also wrote one episode is named in the
    /// credits of others. The sign: the name is credited to one episode only, another file reads it together with a
    /// second writer or director of that episode, and this file reads no such second name. Returns normalized names.
    public static func uncorroborated(text: [String], others: [[String]], credits: [Int: Credits]) -> Set<String> {
        let crew = credits.mapValues { Set(($0.writers + $0.directors).map(normalize)) }
        func read(_ lines: [String]) -> Set<String> { Set(foundNames(text: lines, credits: credits).map(normalize)) }
        let mine = read(text)
        let theirs = others.map(read)
        return mine.filter { name in
            let episodes = crew.values.filter { $0.contains(name) }
            guard episodes.count == 1, let partners = episodes.first?.subtracting([name]) else { return false }
            return mine.isDisjoint(with: partners) && theirs.contains { $0.contains(name) && !$0.isDisjoint(with: partners) }
        }
    }

    /// Turns scores into evidence for the assigner. Nil when the text found nothing useful.
    public static func evidence(_ scores: [Int: Double]) -> ImageEvidence.FileEvidence? {
        let sorted = scores.values.sorted(by: >)
        guard sorted.count >= 2, let best = sorted.first, best >= 1 else { return nil }
        let similarity = scores.mapValues { $0 / best }
        // A clear lead over the runner-up, and enough points, make the text decisive.
        // Two episodes with the same points (a two-parter: same writer and director) still rule out all others,
        // so the lead is measured against the first score below the tied pair.
        var reference = sorted[1]
        if sorted.count >= 3, sorted[1] >= best * 0.99, sorted[2] < best * 0.99 { reference = sorted[2] }
        let lead = (best - reference) / best
        let strength = min(1, lead * 1.5) * min(1, best / 2)
        let tied: Set<Int> = reference == sorted[1] ? [] : Set(scores.filter { $0.value >= best * 0.99 }.keys)
        return ImageEvidence.FileEvidence(similarity: similarity, strength: strength, tied: tied)
    }

    /// Lowercase letters and digits only, accents removed, single spaces.
    public static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
        let mapped = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }
}

/// Mixes two kinds of evidence for one file, each counted by how clear it is.
public extension ImageEvidence.FileEvidence {
    static func combine(_ a: ImageEvidence.FileEvidence?, _ b: ImageEvidence.FileEvidence?) -> ImageEvidence.FileEvidence? {
        guard let a else { return b }
        guard let b else { return a }
        let total = a.strength + b.strength
        guard total > 0 else { return a }
        var similarity: [Int: Double] = [:]
        for id in Set(a.similarity.keys).union(b.similarity.keys) {
            similarity[id] = ((a.similarity[id] ?? 0) * a.strength + (b.similarity[id] ?? 0) * b.strength) / total
        }
        return ImageEvidence.FileEvidence(similarity: similarity, strength: max(a.strength, b.strength), tied: a.tied.union(b.tied))
    }
}
