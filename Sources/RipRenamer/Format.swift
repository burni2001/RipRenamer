import Foundation
import RipRenamerCore

enum Format {
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    static func label(_ label: DiscLabel) -> String {
        var parts = [label.title.isEmpty ? "?" : label.title]
        if let year = label.year { parts.append("(\(year))") }
        if let season = label.season { parts.append("S\(season)") }
        if let disc = label.disc { parts.append("D\(disc)") }
        if let index = label.titleIndex { parts.append(String(format: "t%02d", index)) }
        return parts.joined(separator: " ")
    }

    static func video(_ track: VideoTrack) -> String {
        var parts = ["\(track.codec.uppercased()) \(track.width)×\(track.height)"]
        if let depth = track.bitDepth { parts.append("\(depth)-bit") }
        if let hdr = track.hdr { parts.append(hdr.rawValue) }
        return parts.joined(separator: " · ")
    }

    static func audio(_ track: AudioTrack) -> String {
        var parts = [track.language ?? "und", track.profile ?? track.codec.uppercased(), "\(track.channels) ch"]
        if let title = track.title { parts.append(title) }
        if track.isDefault { parts.append("default") }
        return parts.joined(separator: " · ")
    }

    /// Preview of the quality part of a scene name.
    static func sceneTokens(_ quality: Quality, tag: String) -> String {
        SceneNameBuilder().qualityParts(quality).joined(separator: ".") + "-" + tag
    }

    static func candidate(_ candidate: MovieCandidate) -> String {
        var parts = [candidate.title]
        if let year = candidate.year { parts[0] += " (\(year))" }
        if let runtime = candidate.runtime { parts.append("\(runtime) min") }
        parts.append("\(Int((candidate.score * 100).rounded())) %")
        return parts.joined(separator: " · ")
    }

    static func episode(_ episode: EpisodeInfo) -> String {
        var text = episode.code
        if let name = episode.name { text += " · " + name }
        if let runtime = episode.runtime { text += " · \(runtime) min" }
        return text
    }
}
