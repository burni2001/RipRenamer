import Foundation

/// Pulls a few still frames out of a video with ffmpeg, for comparing with episode stills.
public struct FrameExtractor: Sendable {
    public let ffmpeg: URL
    public let cacheFolder: URL

    public init(ffmpeg: URL, cacheFolder: URL = FrameExtractor.defaultCacheFolder()) {
        self.ffmpeg = ffmpeg
        self.cacheFolder = cacheFolder
    }

    public static func defaultCacheFolder() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RipRenamer/Frames", isDirectory: true)
    }

    /// ffmpeg next to ffprobe, or in the usual Homebrew places.
    public static func locate(nextTo probe: FFProbe?, fileManager: FileManager = .default) -> URL? {
        var candidates: [String] = []
        if let probe { candidates.append(probe.executable.deletingLastPathComponent().appendingPathComponent("ffmpeg").path) }
        candidates += ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        return candidates.first { fileManager.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Times (seconds) to grab: evenly between 8 % and 85 % of the length, skipping intro and credits.
    public static func positions(duration: TimeInterval, count: Int) -> [TimeInterval] {
        guard duration > 0, count > 0 else { return [] }
        let start = duration * 0.08
        let end = duration * 0.85
        guard count > 1 else { return [(start + end) / 2] }
        return (0..<count).map { start + (end - start) * Double($0) / Double(count - 1) }
    }

    /// Returns JPEG frames (cached per file), 480 px wide with the correct aspect for anamorphic DVDs.
    public func frames(for file: URL, duration: TimeInterval, count: Int = 16) async -> [URL] {
        let folder = cacheFolder.appendingPathComponent(FrameExtractor.cacheKey(for: file), isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var result: [URL] = []
        for (index, time) in FrameExtractor.positions(duration: duration, count: count).enumerated() {
            let output = folder.appendingPathComponent(String(format: "frame-%02d.jpg", index))
            if !FileManager.default.fileExists(atPath: output.path) {
                let args = ["-v", "error", "-y", "-ss", String(format: "%.2f", time), "-i", file.path,
                            "-frames:v", "1",
                            "-vf", "scale=trunc(ih*dar/2)*2:ih,setsar=1,scale=480:-2",
                            "-q:v", "4", output.path]
                _ = try? await ProcessRunner.run(ffmpeg, arguments: args)
            }
            if FileManager.default.fileExists(atPath: output.path) { result.append(output) }
        }
        return result
    }

    /// Stable key from path, size and modification date, so a replaced file gets new frames.
    static func cacheKey(for file: URL) -> String {
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let text = "\(file.path)|\(values?.fileSize ?? 0)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}

/// Downloads TheTVDB episode stills once and keeps them in the cache.
public struct StillCache: Sendable {
    public let folder: URL
    let session: URLSession

    public init(folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("RipRenamer/Stills", isDirectory: true),
                session: URLSession = .shared) {
        self.folder = folder
        self.session = session
    }

    public func localURL(for episode: EpisodeInfo) -> URL {
        folder.appendingPathComponent("\(episode.id).jpg")
    }

    /// The local copy of the episode still, downloading it if needed. Nil when TheTVDB has none.
    public func still(for episode: EpisodeInfo) async -> URL? {
        let local = localURL(for: episode)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        guard let remote = episode.imageURL else { return nil }
        do {
            let (data, response) = try await session.data(from: remote)
            guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: local, options: .atomic)
            return local
        } catch {
            return nil
        }
    }
}
