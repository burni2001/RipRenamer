import Foundation

/// Scene-style tokens derived from the tracks, e.g. "1080p", "BluRay", "AVC", "DTS-HD.MA.5.1".
public struct Quality: Sendable, Equatable {
    public var resolution: String?
    public var source: String
    public var video: String
    public var audio: String?
    public var language: String?

    public init(resolution: String?, source: String, video: String, audio: String?, language: String?) {
        self.resolution = resolution
        self.source = source
        self.video = video
        self.audio = audio
        self.language = language
    }

    public init(_ info: MediaInfo) {
        let main = info.mainVideo
        resolution = Quality.resolution(main)
        source = Quality.source(main)
        video = Quality.videoLabel(main)
        audio = Quality.bestAudio(info.audio).map(Quality.audioLabel)
        language = Quality.languageLabel(info.audio)
    }

    // MARK: - Video

    static func resolution(_ video: VideoTrack?) -> String? {
        guard let video else { return nil }
        // Use width too, so letterboxed films (1920x800) still count as 1080p.
        if video.width >= 3200 || video.height >= 1800 { return "2160p" }
        if video.width >= 1800 || video.height >= 1000 { return "1080p" }
        if video.width >= 1200 || video.height >= 700 { return "720p" }
        if video.height > 480 { return "576p" }
        return video.height > 0 ? "480p" : nil
    }

    static func source(_ video: VideoTrack?) -> String {
        guard let video else { return "Unknown" }
        if video.width >= 3200 || video.height >= 1800 { return "UHD.BluRay" }
        if video.width >= 1200 || video.height >= 700 { return "BluRay" }
        return "DVD"
    }

    static func videoLabel(_ video: VideoTrack?) -> String {
        guard let video else { return "" }
        let codec: String
        switch video.codec.lowercased() {
        case "hevc", "h265": codec = "HEVC"
        case "h264", "avc": codec = "AVC"
        case "mpeg2video": codec = "MPEG2"
        case "vc1": codec = "VC-1"
        case "av1": codec = "AV1"
        default: codec = video.codec.uppercased()
        }
        var parts: [String] = []
        if let hdr = video.hdr { parts.append(hdr.rawValue) }
        parts.append(codec)
        if let depth = video.bitDepth, depth >= 10 { parts.append("\(depth)bit") }
        return parts.joined(separator: ".")
    }

    // MARK: - Audio

    static func audioRank(_ track: AudioTrack) -> Int {
        let codec = track.codec.lowercased()
        let profile = (track.profile ?? "").lowercased()
        switch codec {
        case "truehd": return profile.contains("atmos") ? 100 : 90
        case "dts":
            if profile.contains("x") && profile.contains("ma") { return 88 }
            if profile.contains("ma") { return 85 }
            if profile.contains("hra") || profile.contains("hi res") { return 70 }
            return 60
        case let pcm where pcm.hasPrefix("pcm"): return 80
        case "flac": return 78
        case "eac3": return profile.contains("atmos") ? 55 : 50
        case "ac3": return 40
        case "aac": return 30
        default: return 10
        }
    }

    static func bestAudio(_ tracks: [AudioTrack]) -> AudioTrack? {
        tracks.max { (audioRank($0), $0.channels) < (audioRank($1), $1.channels) }
    }

    static func channelLabel(_ channels: Int) -> String {
        switch channels {
        case 1: return "1.0"
        case 2: return "2.0"
        case 3: return "2.1"
        case 6: return "5.1"
        case 7: return "6.1"
        case 8: return "7.1"
        default: return channels > 0 ? "\(channels)ch" : ""
        }
    }

    static func audioLabel(_ track: AudioTrack) -> String {
        let codec = track.codec.lowercased()
        let profile = (track.profile ?? "").lowercased()
        let channels = channelLabel(track.channels)
        let name: String
        var suffix = ""
        switch codec {
        case "truehd":
            name = "TrueHD"
            if profile.contains("atmos") { suffix = ".Atmos" }
        case "dts":
            if profile.contains("ma") { name = "DTS-HD.MA" }
            else if profile.contains("hra") || profile.contains("hi res") { name = "DTS-HD.HRA" }
            else { name = "DTS" }
            if profile.contains("dts:x") || profile.contains("dts-x") { suffix = ".DTS-X" }
        case let pcm where pcm.hasPrefix("pcm"): name = "LPCM"
        case "flac": name = "FLAC"
        case "eac3":
            name = "DDP"
            if profile.contains("atmos") { suffix = ".Atmos" }
        case "ac3": name = "AC3"
        case "aac": name = "AAC"
        default: name = track.codec.uppercased()
        }
        return [name, channels].filter { !$0.isEmpty }.joined(separator: ".") + suffix
    }

    // MARK: - Language

    static let germanCodes: Set<String> = ["ger", "deu", "de", "german"]

    /// "German.DL" for German plus another language, "German" for German only, nil otherwise.
    static func languageLabel(_ tracks: [AudioTrack]) -> String? {
        let languages = Set(tracks.compactMap { $0.language?.lowercased() }.filter { $0 != "und" })
        let hasGerman = !languages.isDisjoint(with: germanCodes)
        let others = languages.subtracting(germanCodes)
        if hasGerman && !others.isEmpty { return "German.DL" }
        if hasGerman { return "German" }
        return nil
    }
}
