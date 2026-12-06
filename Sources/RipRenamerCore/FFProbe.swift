import Foundation

public enum FFProbeError: Error, LocalizedError, Equatable {
    case toolNotFound
    case failed(status: Int32, message: String)
    case invalidOutput(String)

    public var errorDescription: String? {
        switch self {
        case .toolNotFound:
            return "ffprobe was not found. Install it with \"brew install ffmpeg\" or set its path in Settings."
        case let .failed(status, message):
            return "ffprobe failed (exit \(status)): \(message)"
        case let .invalidOutput(detail):
            return "ffprobe returned unreadable output: \(detail)"
        }
    }
}

/// Runs ffprobe and turns its JSON into `MediaInfo`.
public struct FFProbe: Sendable {
    public static let defaultSearchPaths = [
        "/opt/homebrew/bin/ffprobe",
        "/usr/local/bin/ffprobe",
        "/usr/bin/ffprobe"
    ]

    public let executable: URL

    public init(executable: URL) {
        self.executable = executable
    }

    /// Finds ffprobe at the user's override path or in the usual Homebrew locations.
    public static func locate(override: String? = nil,
                              fileManager: FileManager = .default) -> FFProbe? {
        var candidates: [String] = []
        if let override, !override.isEmpty { candidates.append((override as NSString).expandingTildeInPath) }
        candidates += defaultSearchPaths
        for path in candidates where fileManager.isExecutableFile(atPath: path) {
            return FFProbe(executable: URL(fileURLWithPath: path))
        }
        return nil
    }

    public func probe(_ file: URL) async throws -> MediaInfo {
        let args = ["-v", "error", "-print_format", "json",
                    "-show_format", "-show_streams", "-show_chapters", file.path]
        let data = try await ProcessRunner.run(executable, arguments: args)
        return try FFProbe.parse(data)
    }

    // MARK: - JSON parsing

    public static func parse(_ data: Data) throws -> MediaInfo {
        let output: Output
        do {
            output = try JSONDecoder().decode(Output.self, from: data)
        } catch {
            throw FFProbeError.invalidOutput(String(describing: error))
        }

        var info = MediaInfo(
            duration: Double(output.format?.duration ?? "") ?? 0,
            fileSize: Int64(output.format?.size ?? "") ?? 0,
            containerTitle: output.format?.tags?.value(for: "title")
        )

        for stream in output.streams ?? [] {
            switch stream.codec_type {
            case "video":
                // Skip cover art and other still images attached to the file.
                if stream.disposition?.attached_pic == 1 { continue }
                info.video.append(VideoTrack(
                    codec: stream.codec_name ?? "unknown",
                    width: stream.width ?? 0,
                    height: stream.height ?? 0,
                    bitDepth: stream.bitDepth,
                    hdr: stream.hdrFormat
                ))
            case "audio":
                info.audio.append(AudioTrack(
                    codec: stream.codec_name ?? "unknown",
                    profile: stream.profile,
                    channels: stream.channels ?? 0,
                    language: stream.tags?.value(for: "language"),
                    title: stream.tags?.value(for: "title"),
                    isDefault: stream.disposition?.default == 1
                ))
            case "subtitle":
                info.subtitles.append(SubtitleTrack(
                    codec: stream.codec_name ?? "unknown",
                    language: stream.tags?.value(for: "language")
                ))
            default:
                continue
            }
        }

        info.chapters = (output.chapters ?? []).map {
            Chapter(start: Double($0.start_time ?? "") ?? 0,
                    end: Double($0.end_time ?? "") ?? 0,
                    title: $0.tags?.value(for: "title"))
        }
        return info
    }

    struct Output: Decodable {
        var streams: [Stream]?
        var chapters: [ChapterEntry]?
        var format: Format?
    }

    struct Tags: Decodable {
        var values: [String: String]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            values = (try? container.decode([String: String].self)) ?? [:]
        }

        /// Tag keys vary in case between muxers ("title", "TITLE", "language").
        func value(for key: String) -> String? {
            if let exact = values[key] { return exact.nilIfBlank }
            return values.first { $0.key.lowercased() == key.lowercased() }?.value.nilIfBlank
        }
    }

    struct Disposition: Decodable {
        var `default`: Int?
        var attached_pic: Int?
    }

    struct SideData: Decodable {
        var side_data_type: String?
    }

    struct Stream: Decodable {
        var codec_type: String?
        var codec_name: String?
        var profile: String?
        var width: Int?
        var height: Int?
        var pix_fmt: String?
        var bits_per_raw_sample: String?
        var color_transfer: String?
        var channels: Int?
        var tags: Tags?
        var disposition: Disposition?
        var side_data_list: [SideData]?

        var bitDepth: Int? {
            if let raw = bits_per_raw_sample, let value = Int(raw), value > 0 { return value }
            guard let pix = pix_fmt else { return nil }
            if pix.contains("12le") || pix.contains("12be") { return 12 }
            if pix.contains("10le") || pix.contains("10be") { return 10 }
            return 8
        }

        var hdrFormat: HDRFormat? {
            let dolbyVision = side_data_list?.contains {
                ($0.side_data_type ?? "").localizedCaseInsensitiveContains("DOVI")
            } ?? false
            let pq = color_transfer == "smpte2084"
            switch (dolbyVision, pq) {
            case (true, true): return .dolbyVisionHDR10
            case (true, false): return .dolbyVision
            case (false, true): return .hdr10
            default: return color_transfer == "arib-std-b67" ? .hlg : nil
            }
        }
    }

    struct ChapterEntry: Decodable {
        var start_time: String?
        var end_time: String?
        var tags: Tags?
    }

    struct Format: Decodable {
        var duration: String?
        var size: String?
        var tags: Tags?
    }
}

extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
