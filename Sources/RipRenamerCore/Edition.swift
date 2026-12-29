import Foundation

/// Cuts and editions that belong in a movie name, e.g. "Extended" or "Directors.Cut".
public enum Edition {
    /// Pattern → scene token. Checked in this order; the first hits win.
    static let known: [(pattern: String, token: String)] = [
        (#"director'?s[ ._-]*cut|\bDC\b"#, "Directors.Cut"),
        (#"\bextended\b"#, "Extended"),
        (#"\bunrated\b"#, "Unrated"),
        (#"\buncut\b"#, "Uncut"),
        (#"\btheatrical\b|\bkinofassung\b"#, "THEATRICAL"),
        (#"\bremastered\b"#, "REMASTERED"),
        (#"\bspecial[ ._-]*edition\b"#, "Special.Edition"),
        (#"\bultimate[ ._-]*(?:cut|edition)\b"#, "Ultimate.Cut"),
        (#"\bfinal[ ._-]*cut\b"#, "Final.Cut"),
        (#"\bimax\b"#, "IMAX")
    ]

    /// Finds edition words in a disc label or file name, e.g. "RAMBO_EXTENDED" → "Extended".
    public static func detect(in text: String) -> String? {
        let text = spaced(text)
        let tokens = known.compactMap { entry -> String? in
            text.range(of: entry.pattern, options: [.regularExpression, .caseInsensitive]) != nil ? entry.token : nil
        }
        return tokens.isEmpty ? nil : tokens.joined(separator: ".")
    }

    /// The edition an episode file already names behind its episode code, so renaming it again keeps it.
    /// Words that belong to the episode's title are none.
    public static func ofEpisode(fileName: String, title: String?) -> String? {
        let name = (fileName as NSString).deletingPathExtension
        guard let code = name.range(of: #"(?i)(S\d{1,2}[ ._-]*E\d{1,3}|\b\d{1,2}x\d{2,3}\b)"#, options: .regularExpression),
              let found = detect(in: String(name[code.upperBound...])) else { return nil }
        let own = Set(detect(in: title ?? "")?.components(separatedBy: ".") ?? [])
        // Tokens like "Directors.Cut" hold dots themselves: compare them whole.
        let tokens = known.map(\.token).filter { token in
            ".\(found).".contains(".\(token).") && !token.components(separatedBy: ".").allSatisfy(own.contains)
        }
        return tokens.isEmpty ? nil : tokens.joined(separator: ".")
    }

    /// "RAMBO_EXTENDED.mkv" -> "RAMBO EXTENDED mkv", so word boundaries work.
    static func spaced(_ text: String) -> String {
        text.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ")
    }

    /// Removes edition words from a title before it is searched.
    public static func strip(_ title: String) -> String {
        var result = spaced(title)
        for entry in known {
            result = result.replacingOccurrences(of: entry.pattern, with: " ",
                                                 options: [.regularExpression, .caseInsensitive])
        }
        result = result.replacingOccurrences(of: #"\b(edition|version|cut)\b"#, with: " ",
                                             options: [.regularExpression, .caseInsensitive])
        return result.split(separator: " ").joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
    }
}
