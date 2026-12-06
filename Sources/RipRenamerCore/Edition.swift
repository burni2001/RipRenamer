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
