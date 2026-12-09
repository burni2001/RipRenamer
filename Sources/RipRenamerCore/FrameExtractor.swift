import Foundation

/// Pulls key frames out of a video with ffmpeg, for comparing with episode stills.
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

    /// Every key frame (at most one per `spacing` seconds), skipping the first minute and the last
    /// two and a half ("previously" recaps and "next time" trailers show other episodes).
    /// Only key frames are decoded, so this is fast. Cached per file; 320 px wide, correct aspect for anamorphic DVDs.
    public func keyframes(for file: URL, duration: TimeInterval, spacing: Double = 2) async -> [URL] {
        let (start, length) = FrameExtractor.window(duration: duration)
        return await extract(file, start: start, length: length, spacing: spacing, width: 320, suffix: "k")
    }

    /// Frames from the opening minutes, where series show "Written by" and "Directed by".
    /// Key frames at most every 2 seconds, large enough to read the text.
    public func openingCreditFrames(for file: URL, duration: TimeInterval) async -> [URL] {
        await extract(file, start: 0, length: min(duration, FrameExtractor.openingCredits),
                      spacing: 2, width: 1280, suffix: "c1s2")
    }

    /// Frames from the end credits (the cast). Empty for very short files.
    public func endCreditFrames(for file: URL, duration: TimeInterval) async -> [URL] {
        guard duration > FrameExtractor.openingCredits + FrameExtractor.endCredits else { return [] }
        return await extract(file, start: duration - FrameExtractor.endCredits, length: nil,
                             spacing: 2, width: 1280, suffix: "c2s2")
    }

    /// Seconds searched for opening and end credits.
    public static let openingCredits: TimeInterval = 7 * 60
    public static let endCredits: TimeInterval = 3 * 60

    func extract(_ file: URL, start: TimeInterval, length: TimeInterval?, spacing: Double, width: Int,
                 suffix: String) async -> [URL] {
        let folder = cacheFolder.appendingPathComponent(FrameExtractor.cacheKey(for: file) + "-" + suffix,
                                                        isDirectory: true)
        let done = folder.appendingPathComponent(".done")
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: done.path) {
            try? fileManager.removeItem(at: folder)
            try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            var args = ["-v", "error", "-y", "-skip_frame", "nokey"]
            if start > 0 { args += ["-ss", String(format: "%.2f", start)] }
            args += ["-i", file.path]
            if let length, length > 0 { args += ["-t", String(format: "%.2f", length)] }
            args += ["-an", "-sn",
                     "-vf", "select='isnan(prev_selected_t)+gte(t-prev_selected_t,\(spacing))',"
                         + "scale=trunc(ih*dar/2)*2:ih,setsar=1,scale='min(\(width),iw)':-2",
                     "-fps_mode", "vfr", "-q:v", "4",
                     folder.appendingPathComponent("f%05d.jpg").path]
            if (try? await ProcessRunner.run(ffmpeg, arguments: args)) != nil {
                fileManager.createFile(atPath: done.path, contents: Data())
            }
        }
        let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".jpg") }.sorted().map { folder.appendingPathComponent($0) }
    }

    /// Start and length of the part of the file to search.
    static func window(duration: TimeInterval) -> (start: TimeInterval, length: TimeInterval?) {
        guard duration > 10 * 60 else { return (0, nil) }
        return (60, duration - 60 - 150)
    }

    /// Stable key from path, size and modification date, so a replaced file gets new frames.
    public static func cacheKey(for file: URL) -> String {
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
        guard let remote = episode.imageURL else { return nil }
        return await download(remote, to: localURL(for: episode))
    }

    /// Any other reference image (e.g. TMDB stills), cached under `name`.
    public func image(_ remote: URL, name: String) async -> URL? {
        await download(remote, to: folder.appendingPathComponent(name + ".jpg"))
    }

    func download(_ remote: URL, to local: URL) async -> URL? {
        if FileManager.default.fileExists(atPath: local.path) { return local }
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
