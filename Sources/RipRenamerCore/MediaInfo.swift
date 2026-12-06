import Foundation

/// Technical facts about one video file, read with ffprobe.
public struct MediaInfo: Sendable, Equatable {
    public var duration: TimeInterval
    public var fileSize: Int64
    /// Container title tag. MakeMKV writes the disc name here.
    public var containerTitle: String?
    public var video: [VideoTrack]
    public var audio: [AudioTrack]
    public var subtitles: [SubtitleTrack]
    public var chapters: [Chapter]

    public init(duration: TimeInterval, fileSize: Int64 = 0, containerTitle: String? = nil,
                video: [VideoTrack] = [], audio: [AudioTrack] = [],
                subtitles: [SubtitleTrack] = [], chapters: [Chapter] = []) {
        self.duration = duration
        self.fileSize = fileSize
        self.containerTitle = containerTitle
        self.video = video
        self.audio = audio
        self.subtitles = subtitles
        self.chapters = chapters
    }

    public var mainVideo: VideoTrack? { video.first }
}

public enum HDRFormat: String, Sendable, Equatable {
    case hdr10 = "HDR10"
    case hlg = "HLG"
    case dolbyVision = "DV"
    case dolbyVisionHDR10 = "DV.HDR10"
}

public struct VideoTrack: Sendable, Equatable {
    public var codec: String
    public var width: Int
    public var height: Int
    public var bitDepth: Int?
    public var hdr: HDRFormat?

    public init(codec: String, width: Int, height: Int, bitDepth: Int? = nil, hdr: HDRFormat? = nil) {
        self.codec = codec
        self.width = width
        self.height = height
        self.bitDepth = bitDepth
        self.hdr = hdr
    }
}

public struct AudioTrack: Sendable, Equatable {
    public var codec: String
    /// ffprobe profile, e.g. "DTS-HD MA" or "Dolby TrueHD + Dolby Atmos".
    public var profile: String?
    public var channels: Int
    /// ISO 639-2 code as stored in the file, e.g. "ger", "deu", "eng".
    public var language: String?
    public var title: String?
    public var isDefault: Bool

    public init(codec: String, profile: String? = nil, channels: Int, language: String? = nil,
                title: String? = nil, isDefault: Bool = false) {
        self.codec = codec
        self.profile = profile
        self.channels = channels
        self.language = language
        self.title = title
        self.isDefault = isDefault
    }
}

public struct SubtitleTrack: Sendable, Equatable {
    public var codec: String
    public var language: String?

    public init(codec: String, language: String? = nil) {
        self.codec = codec
        self.language = language
    }
}

public struct Chapter: Sendable, Equatable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var title: String?

    public init(start: TimeInterval, end: TimeInterval, title: String? = nil) {
        self.start = start
        self.end = end
        self.title = title
    }

    public var duration: TimeInterval { end - start }
}
