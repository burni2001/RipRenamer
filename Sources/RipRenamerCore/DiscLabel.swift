import Foundation

/// What a MakeMKV disc name or file name says about its content.
/// Example: "Doctor Who Series 4 Disc 1_t00" -> title "Doctor Who", season 4, disc 1, title index 0.
public struct DiscLabel: Sendable, Equatable {
    public var title: String
    public var year: Int?
    public var season: Int?
    public var disc: Int?
    /// MakeMKV's title number from the "_t00" file suffix.
    public var titleIndex: Int?
    /// Copy number from a " #2" before the "_t00" suffix: autorip.sh numbers discs whose names collide.
    public var ripCopy: Int?

    public init(title: String, year: Int? = nil, season: Int? = nil, disc: Int? = nil, titleIndex: Int? = nil,
                ripCopy: Int? = nil) {
        self.title = title
        self.year = year
        self.season = season
        self.disc = disc
        self.titleIndex = titleIndex
        self.ripCopy = ripCopy
    }

    public var looksLikeSeries: Bool { season != nil }
}

public enum DiscLabelParser {
    /// Parses a disc label or file name (with or without ".mkv").
    public static func parse(_ raw: String) -> DiscLabel {
        var text = raw
        if text.lowercased().hasSuffix(".mkv") { text = String(text.dropLast(4)) }

        var titleIndex: Int?
        if let match = firstMatch(#"_t(\d{1,3})$"#, in: text) {
            titleIndex = Int(match.groups[0])
            text = String(text[..<match.range.lowerBound])
        }
        var ripCopy: Int?
        if let match = firstMatch(#" #(\d{1,3})$"#, in: text) {
            ripCopy = Int(match.groups[0])
            text = String(text[..<match.range.lowerBound])
        }

        // Separators used on discs and in scene names become spaces.
        text = text.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: ".", with: " ")
        text = collapseSpaces(text)

        var season: Int?
        var disc: Int?
        var year: Int?

        // "The Complete Specials" discs hold season 0.
        if let match = firstMatch(#"(?i)\b(?:the\s+)?(?:complete\s+)?specials\b"#, in: text) {
            season = 0
            text.replaceSubrange(match.range, with: " ")
        }

        // Combined forms first: "S1D2", "S01 D02", "S1 DISC 2".
        if let match = firstMatch(#"(?i)\bS(\d{1,2})\s*(?:D|DISC|DISK)\s*(\d{1,2})\b"#, in: text) {
            season = Int(match.groups[0])
            disc = Int(match.groups[1])
            text.replaceSubrange(match.range, with: " ")
        }
        // German "10. Staffel" ("." is already a space here), also "10 Season".
        if season == nil, let match = firstMatch(#"(?i)\b0*(\d{1,2})\s*(?:STAFFEL|SEASON)\b"#, in: text) {
            season = Int(match.groups[0])
            text.replaceSubrange(match.range, with: " ")
        }
        if season == nil,
           let match = firstMatch(#"(?i)\b(?:SEASON|SERIES|STAFFEL|S)\s*0*(\d{1,2})\b"#, in: text) {
            season = Int(match.groups[0])
            text.replaceSubrange(match.range, with: " ")
        }
        if disc == nil,
           let match = firstMatch(#"(?i)\b(?:DISC|DISK|DVD|BD|D)\s*0*(\d{1,2})\b"#, in: text) {
            disc = Int(match.groups[0])
            text.replaceSubrange(match.range, with: " ")
        }
        // Authoring tool labels such as "Ninja Scroll Pal B1": a trailing "B1" is the disc, PAL/NTSC the video standard.
        if disc == nil, let match = firstMatch(#"(?i)\bB\s*0*(\d)\s*$"#, in: text) {
            disc = Int(match.groups[0])
            text.replaceSubrange(match.range, with: " ")
        }
        text = text.replacingOccurrences(of: #"(?i)\s+(?:PAL|NTSC)\s*$"#, with: "", options: .regularExpression)
        if let match = firstMatch(#"\(?\b(19\d{2}|20\d{2})\b\)?"#, in: text) {
            year = Int(match.groups[0])
            text.replaceSubrange(match.range, with: " ")
        }

        // Media format words ("BR", "UHD", "Blu-ray") are not part of the title.
        text = text.replacingOccurrences(of: #"\b(?:BR|BD|UHD|DVD|4K)\b|(?i:\bblu[ -]?ray\b)"#,
                                         with: " ", options: .regularExpression)

        // Box set words are not part of the title.
        text = text.replacingOccurrences(of: #"(?i)\b(?:the\s+)?complete\b(?:\s+(?:series|season|collection)\b)?|\bbox\s*set\b|\b(?:komplett|gesamt)\s*(?:box|serie|edition)\b|\b(?:die\s+)?komplett(?:e[nrms]?)?\b"#,
                                         with: " ", options: .regularExpression)
        // Dashes left behind by removed words ("Show - Staffel 9 - Komplettbox") collapse to one.
        text = text.replacingOccurrences(of: #"(?:\s*-\s*){2,}"#, with: " - ", options: .regularExpression)
        var title = collapseSpaces(text)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        if title == title.uppercased(), title.rangeOfCharacter(from: .letters) != nil {
            title = title.lowercased().capitalized
        }

        return DiscLabel(title: title, year: year, season: season, disc: disc, titleIndex: titleIndex,
                         ripCopy: ripCopy)
    }

    // MARK: - Helpers

    struct Match {
        var range: Range<String.Index>
        var groups: [String]
    }

    static func firstMatch(_ pattern: String, in text: String) -> Match? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(text.startIndex..., in: text)
        guard let result = regex.firstMatch(in: text, range: nsRange),
              let range = Range(result.range, in: text) else { return nil }
        var groups: [String] = []
        for index in 1..<result.numberOfRanges {
            if let groupRange = Range(result.range(at: index), in: text) {
                groups.append(String(text[groupRange]))
            } else {
                groups.append("")
            }
        }
        return Match(range: range, groups: groups)
    }

    static func collapseSpaces(_ text: String) -> String {
        text.split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }
}
