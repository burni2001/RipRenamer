import Foundation

/// Marks the parts of a new name that differ from the old one, token by token.
/// Tokens are the words between dots, spaces, dashes, underscores and brackets, so
/// "Heat.1995.1080p" against "Heat.1995.German.DL.1080p" marks only "German.DL".
public enum NameDiff {
    public struct Segment: Equatable, Sendable {
        public var text: String
        public var changed: Bool

        public init(_ text: String, changed: Bool) {
            self.text = text
            self.changed = changed
        }
    }

    static let separators: Set<Character> = [".", " ", "-", "_", "(", ")", "[", "]"]

    /// The new name in segments; adjacent segments with the same mark are merged.
    public static func segments(old: String, new: String) -> [Segment] {
        let newTokens = tokens(new)
        let oldWords = tokens(old).filter { !$0.separator }.map(\.text)
        let newWordIndices = newTokens.indices.filter { !newTokens[$0].separator }
        let kept = commonWords(oldWords, newWordIndices.map { newTokens[$0].text })
        var changed = [Bool](repeating: false, count: newTokens.count)
        for (position, index) in newWordIndices.enumerated() where !kept.contains(position) {
            changed[index] = true
        }
        // A separator is changed when the words on both sides are, or when it stands at
        // the start or end next to a changed word.
        for index in newTokens.indices where newTokens[index].separator {
            let before = index > 0 ? changed[index - 1] : nil
            let after = index + 1 < newTokens.count ? changed[index + 1] : nil
            changed[index] = (before ?? after ?? false) && (after ?? before ?? false)
        }
        var result: [Segment] = []
        for (token, mark) in zip(newTokens, changed) {
            if let last = result.last, last.changed == mark {
                result[result.count - 1].text += token.text
            } else {
                result.append(Segment(token.text, changed: mark))
            }
        }
        return result
    }

    struct Token { var text: String; var separator: Bool }

    static func tokens(_ text: String) -> [Token] {
        var result: [Token] = []
        for character in text {
            let separator = separators.contains(character)
            if let last = result.last, last.separator == separator {
                result[result.count - 1].text.append(character)
            } else {
                result.append(Token(text: String(character), separator: separator))
            }
        }
        return result
    }

    /// Positions in `new` of the words that are part of the longest common subsequence.
    static func commonWords(_ old: [String], _ new: [String]) -> Set<Int> {
        guard !old.isEmpty, !new.isEmpty else { return [] }
        var table = [[Int]](repeating: [Int](repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                table[i][j] = old[i] == new[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var kept = Set<Int>()
        var i = 0, j = 0
        while i < old.count, j < new.count {
            if old[i] == new[j] {
                kept.insert(j)
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return kept
    }
}
