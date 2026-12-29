import Foundation

/// Which optional parts a scene name contains. Title, year and the episode code are always there.
/// The default (everything on) gives the usual full scene name.
public struct SceneNameOptions: Codable, Equatable, Sendable {
    public var episodeTitle = true
    public var edition = true
    public var language = true
    public var resolution = true
    public var source = true
    public var remux = true
    public var hdrAndBitDepth = true
    public var videoCodec = true
    public var audioCodec = true
    public var audioChannels = true
    public var releaseTag = true

    public init() {}
}

/// Builds scene-style names such as
/// "The.Matrix.1999.German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe".
public struct SceneNameBuilder: Sendable {
    public var tag: String
    public var remuxToken: String
    public var options = SceneNameOptions()

    public static let defaultTag = "boe"

    /// The release group tag from user input: letters and digits only, a leading "-" is ignored.
    /// Nil when it is empty or contains anything else.
    public static func validTag(_ raw: String) -> String? {
        let text = String(raw.trimmingCharacters(in: .whitespaces).drop { $0 == "-" })
        guard !text.isEmpty, text.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }) else { return nil }
        return text
    }

    public init(tag: String = SceneNameBuilder.defaultTag, remuxToken: String = "REMUX",
                options: SceneNameOptions = SceneNameOptions()) {
        self.tag = tag
        self.remuxToken = remuxToken
        self.options = options
    }

    private var suffix: String { options.releaseTag && !tag.isEmpty ? "-" + tag : "" }

    public func movieName(title: String, year: Int?, edition: String?, quality: Quality) -> String {
        var parts = [SceneNameBuilder.sceneTitle(title)]
        if let year { parts.append(String(year)) }
        if options.edition, let edition = edition?.nilIfBlank { parts.append(SceneNameBuilder.sceneTitle(edition)) }
        parts += qualityParts(quality)
        return SceneNameBuilder.join(parts) + suffix
    }

    /// "Doctor.Who.2005.S01E01.Rose.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe"
    /// A double episode gets both numbers: "S01E01E02". An edition follows the title: "Rock.Show.Extended".
    public func episodeName(series: String, year: Int?, season: Int, episode: Int, endEpisode: Int? = nil,
                            title: String?, edition: String? = nil, quality: Quality) -> String {
        var parts = [SceneNameBuilder.sceneTitle(series)]
        if let year { parts.append(String(year)) }
        parts.append(String(format: "S%02dE%02d", season, episode)
                     + (endEpisode.map { String(format: "E%02d", $0) } ?? ""))
        if options.episodeTitle, let title = title?.nilIfBlank { parts.append(SceneNameBuilder.sceneTitle(title)) }
        if options.edition, let edition = edition?.nilIfBlank { parts.append(SceneNameBuilder.sceneTitle(edition)) }
        parts += qualityParts(quality)
        return SceneNameBuilder.join(parts) + suffix
    }

    /// An episode as both the rip flow and Rename Library name it, so a file named by one stays unchanged
    /// in the other. A double episode gets both numbers and one title without its "(1)".
    /// `title` overrides the episode's own title (another language).
    public func episodeName(series: SeriesCandidate, episode: EpisodeInfo, second: EpisodeInfo? = nil,
                            title: String? = nil, edition: String? = nil, quality: Quality) -> String {
        var title = title ?? episode.name
        if second != nil {
            // "Children of the Gods (1)" + "(2)": one title without the part number.
            title = title.map { $0.replacingOccurrences(of: #"\s*\(\d+\)\s*$"#, with: "", options: .regularExpression) }
        }
        return episodeName(series: series.name, year: series.year, season: episode.season, episode: episode.number,
                           endEpisode: second?.number, title: title, edition: edition, quality: quality)
    }

    public func movieFolder(name: String, tmdbID: Int) -> String {
        "\(name) [tmdbid-\(tmdbID)]"
    }

    public func qualityParts(_ quality: Quality) -> [String] {
        let o = options
        var video: String? = quality.video
        var audio: String? = quality.audio
        if let pieces = quality.parts {
            if !(o.hdrAndBitDepth && o.videoCodec) {
                video = [o.hdrAndBitDepth ? pieces.hdr : nil, o.videoCodec ? pieces.videoCodec : nil,
                         o.hdrAndBitDepth ? pieces.bitDepth : nil].compactMap { $0 }.joined(separator: ".")
            }
            if !(o.audioCodec && o.audioChannels) {
                audio = [o.audioCodec ? pieces.audioCodec : nil, o.audioChannels ? pieces.audioChannels : nil]
                    .compactMap { $0 }.joined(separator: ".")
            }
        } else {
            // Built by hand without the pieces: the whole text goes with the codec toggles.
            if !o.videoCodec { video = nil }
            if !o.audioCodec { audio = nil }
        }
        return [o.language ? quality.language : nil, o.resolution ? quality.resolution : nil,
                o.source ? quality.source : nil, o.remux ? remuxToken : nil, video, audio]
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
