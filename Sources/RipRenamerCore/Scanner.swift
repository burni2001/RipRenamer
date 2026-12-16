import Foundation

/// One scanned file with everything the app knows about it.
public struct ScanItem: Sendable, Identifiable, Equatable {
    public var id: URL { url }
    public var url: URL
    public var info: MediaInfo?
    public var label: DiscLabel
    public var classification: Classification?
    public var quality: Quality?
    public var error: String?
    /// Modification date when the file was read: with the size it tells a later scan the file is unchanged.
    public var modified: Date?

    public init(url: URL, info: MediaInfo?, label: DiscLabel, classification: Classification? = nil,
                quality: Quality? = nil, error: String? = nil, modified: Date? = nil) {
        self.modified = modified
        self.url = url
        self.info = info
        self.label = label
        self.classification = classification
        self.quality = quality
        self.error = error
    }

    /// Track layout fingerprint for duplicate detection.
    var trackLayout: String {
        guard let info else { return "" }
        let video = info.video.map { "\($0.codec)\($0.width)x\($0.height)" }
        let audio = info.audio.map { "\($0.codec)\($0.channels)\($0.language ?? "")" }
        return (video + audio).joined(separator: "|") + "|s\(info.subtitles.count)"
    }

    /// Files from the same disc share folder and disc label.
    var discKey: String {
        [url.deletingLastPathComponent().path,
         label.title.lowercased(),
         label.season.map(String.init) ?? "",
         label.disc.map(String.init) ?? "",
         label.ripCopy.map(String.init) ?? ""].joined(separator: "#")
    }
}

public enum Scanner {
    public static let videoExtensions: Set<String> = ["mkv"]

    /// Finds MKV files in a folder and its subfolders, sorted by path.
    public static func findVideos(in folder: URL, fileManager: FileManager = .default) -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator
        where videoExtensions.contains(url.pathExtension.lowercased()) {
            files.append(url)
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Probes all files (a few at a time), then classifies each disc as a whole.
    public static func scan(folder: URL, probe: FFProbe, maxConcurrent: Int = 4,
                            reuse: [URL: ScanItem] = [:],
                            progress: (@Sendable (Int, Int) -> Void)? = nil) async -> [ScanItem] {
        let files = findVideos(in: folder)
        // Files that are still the same (path, size, date) keep what the app knows about them: no new ffprobe run.
        var kept: [URL: ScanItem] = [:]
        var fresh: [URL] = []
        for file in files {
            if let old = reuse[file], canReuse(old, at: file) { kept[file] = old } else { fresh.append(file) }
        }
        let probed = await probeAll(fresh, probe: probe, maxConcurrent: maxConcurrent, progress: progress)
        let probedByURL = Dictionary(probed.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        var items = files.compactMap { kept[$0] ?? probedByURL[$0] }
        classify(&items, only: Set(probed.map(\.url)))
        return items
    }

    /// The file on disk is the one the item was read from.
    public static func canReuse(_ item: ScanItem, at file: URL) -> Bool {
        guard let info = item.info, let modified = item.modified else { return false }
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return Int64(values?.fileSize ?? -1) == info.fileSize && values?.contentModificationDate == modified
    }

    /// Probes the given files without classifying them (for tests against known files).
    public static func probeFiles(_ files: [URL], probe: FFProbe, maxConcurrent: Int = 4,
                                  progress: (@Sendable (Int, Int) -> Void)? = nil) async -> [ScanItem] {
        await probeAll(files, probe: probe, maxConcurrent: maxConcurrent, progress: progress)
    }

    static func probeAll(_ files: [URL], probe: FFProbe, maxConcurrent: Int,
                         progress: (@Sendable (Int, Int) -> Void)?) async -> [ScanItem] {
        var results = [ScanItem?](repeating: nil, count: files.count)
        await withTaskGroup(of: (Int, ScanItem).self) { group in
            var next = 0
            var done = 0
            while next < min(maxConcurrent, files.count) {
                let index = next
                let file = files[index]
                group.addTask { (index, await probeOne(file, probe: probe)) }
                next += 1
            }
            for await (index, item) in group {
                results[index] = item
                done += 1
                progress?(done, files.count)
                if next < files.count {
                    let nextIndex = next
                    let file = files[nextIndex]
                    group.addTask { (nextIndex, await probeOne(file, probe: probe)) }
                    next += 1
                }
            }
        }
        return results.compactMap { $0 }
    }

    static func probeOne(_ file: URL, probe: FFProbe) async -> ScanItem {
        do {
            let info = try await probe.probe(file)
            var item = makeItem(url: file, info: info)
            item.modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return item
        } catch {
            return ScanItem(url: file, info: nil,
                            label: DiscLabelParser.parse(file.lastPathComponent),
                            error: error.localizedDescription)
        }
    }

    /// Builds an item from probe results. The container title (the disc name from MakeMKV)
    /// wins over the file name, but the "_t00" index always comes from the file name.
    public static func makeItem(url: URL, info: MediaInfo) -> ScanItem {
        let fromFile = DiscLabelParser.parse(url.lastPathComponent)
        var label = fromFile
        if let title = info.containerTitle {
            label = DiscLabelParser.parse(title)
            label.titleIndex = fromFile.titleIndex
            label.ripCopy = fromFile.ripCopy
            if label.title.isEmpty { label.title = fromFile.title }
            label.season = label.season ?? fromFile.season
            label.disc = label.disc ?? fromFile.disc
            label.year = label.year ?? fromFile.year
        }
        return ScanItem(url: url, info: info, label: label, quality: Quality(info))
    }

    /// Groups items by disc and classifies each group.
    /// With `only`, the whole disc is looked at but just the listed files get the result: the others keep theirs.
    public static func classify(_ items: inout [ScanItem], only: Set<URL>? = nil) {
        let groups = Dictionary(grouping: items.indices.filter { items[$0].info != nil }) { items[$0].discKey }
        for indices in groups.values {
            let titles = indices.map { index -> DiscTitle in
                let item = items[index]
                return DiscTitle(id: item.url.lastPathComponent, duration: item.info!.duration,
                                 label: item.label, trackLayout: item.trackLayout,
                                 fileSize: item.info!.fileSize)
            }
            let result = Classifier.classify(disc: titles)
            for index in indices where only?.contains(items[index].url) ?? true {
                items[index].classification = result[items[index].url.lastPathComponent]
            }
        }
    }
}
