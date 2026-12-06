import Foundation

/// The series folders already in the library, e.g. "Doctor Who (2005)" or "Futurama [tvdbid-73871]".
/// Used as a hint when several TheTVDB series share a name.
public struct LibraryIndex: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var folder: URL
        public var name: String
        public var year: Int?
        public var tvdbID: Int?

        public init(folder: URL, name: String, year: Int? = nil, tvdbID: Int? = nil) {
            self.folder = folder
            self.name = name
            self.year = year
            self.tvdbID = tvdbID
        }
    }

    public var entries: [Entry]

    public init(entries: [Entry]) {
        self.entries = entries
    }

    /// Lists the folders directly inside each library root. Unmounted roots are skipped.
    public static func load(roots: [URL], fileManager: FileManager = .default) -> LibraryIndex {
        var entries: [Entry] = []
        for root in roots {
            let folders = (try? fileManager.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                entries.append(parse(folder))
            }
        }
        return LibraryIndex(entries: entries)
    }

    static func parse(_ folder: URL) -> Entry {
        var name = folder.lastPathComponent
        var tvdbID: Int?
        if let match = DiscLabelParser.firstMatch(#"\[tvdbid-(\d+)\]"#, in: name) {
            tvdbID = Int(match.groups[0])
            name.replaceSubrange(match.range, with: "")
        }
        var year: Int?
        if let match = DiscLabelParser.firstMatch(#"\((\d{4})\)"#, in: name) {
            year = Int(match.groups[0])
            name.replaceSubrange(match.range, with: "")
        }
        name = name.trimmingCharacters(in: .whitespaces)
        return Entry(folder: folder, name: name, year: year, tvdbID: tvdbID)
    }

    /// Library folders whose name matches the search text.
    public func matches(for query: String) -> [Entry] {
        entries.filter { MovieMatcher.similarity($0.name, query) == 1 }
    }

    /// The candidate the library points to, if exactly one fits: by TheTVDB ID, else by year.
    public func preferredCandidate(for query: String, among candidates: [SeriesCandidate]) -> SeriesCandidate? {
        let hits = matches(for: query)
        let byID = candidates.filter { candidate in hits.contains { $0.tvdbID == candidate.id } }
        if byID.count == 1 { return byID[0] }
        let years = Set(hits.compactMap(\.year))
        let byYear = candidates.filter { candidate in candidate.year.map { years.contains($0) } ?? false }
        return byYear.count == 1 ? byYear[0] : nil
    }

    /// Candidates that already have a folder in the library, for sorting them first in the picker.
    public func isInLibrary(_ candidate: SeriesCandidate, query: String) -> Bool {
        matches(for: query).contains { $0.tvdbID == candidate.id || ($0.year != nil && $0.year == candidate.year) }
    }
}
