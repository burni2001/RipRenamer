import Foundation

/// Builds scene-style names such as
/// "The.Matrix.1999.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe".
public struct SceneNameBuilder: Sendable {
    public var tag: String
    public var remuxToken: String

    public static let defaultTag = "boe"

    /// The release group tag from user input: letters and digits only, a leading "-" is ignored.
    /// Nil when it is empty or contains anything else.
    public static func validTag(_ raw: String) -> String? {
        let text = String(raw.trimmingCharacters(in: .whitespaces).drop { $0 == "-" })
        guard !text.isEmpty, text.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }) else { return nil }
        return text
    }

    public init(tag: String = SceneNameBuilder.defaultTag, remuxToken: String = "REMUX") {
        self.tag = tag
        self.remuxToken = remuxToken
    }

    public func movieName(title: String, year: Int?, edition: String?, quality: Quality) -> String {
        var parts = [SceneNameBuilder.sceneTitle(title)]
        if let year { parts.append(String(year)) }
        if let edition = edition?.nilIfBlank { parts.append(SceneNameBuilder.sceneTitle(edition)) }
        parts += qualityParts(quality)
        return SceneNameBuilder.join(parts) + "-" + tag
    }

    /// "Doctor.Who.2005.S01E01.Rose.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe"
    public func episodeName(series: String, year: Int?, season: Int, episode: Int,
                            title: String?, quality: Quality) -> String {
        var parts = [SceneNameBuilder.sceneTitle(series)]
        if let year { parts.append(String(year)) }
        parts.append(String(format: "S%02dE%02d", season, episode))
        if let title = title?.nilIfBlank { parts.append(SceneNameBuilder.sceneTitle(title)) }
        parts += qualityParts(quality)
        return SceneNameBuilder.join(parts) + "-" + tag
    }

    public func movieFolder(name: String, tmdbID: Int) -> String {
        "\(name) [tmdbid-\(tmdbID)]"
    }

    public func qualityParts(_ quality: Quality) -> [String] {
        [quality.language, quality.resolution, quality.source, remuxToken, quality.video, quality.audio]
            .compactMap { $0?.nilIfBlank }
    }

    static func join(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: ".")
            .replacingOccurrences(of: #"\.{2,}"#, with: ".", options: .regularExpression)
    }

    /// Turns a title into scene form: umlauts spelled out, accents dropped,
    /// "&" as "and", punctuation removed, words joined with dots.
    public static func sceneTitle(_ title: String) -> String {
        var text = title
        let umlauts = ["ä": "ae", "ö": "oe", "ü": "ue", "Ä": "Ae", "Ö": "Oe", "Ü": "Ue", "ß": "ss"]
        for (umlaut, replacement) in umlauts {
            text = text.replacingOccurrences(of: umlaut, with: replacement)
        }
        text = text.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        text = text.replacingOccurrences(of: "&", with: " and ")
        // Apostrophes vanish ("Director's" -> "Directors"); other punctuation separates words.
        text = text.replacingOccurrences(of: #"['’`´]"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+-\s+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[^A-Za-z0-9\-]+"#, with: " ", options: .regularExpression)
        return text.split(separator: " ").joined(separator: ".")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
    }
}
