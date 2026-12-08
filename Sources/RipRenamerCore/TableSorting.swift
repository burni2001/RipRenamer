import Foundation

/// Columns the file table can be sorted by.
public enum SortColumn: String, Codable, Sendable, CaseIterable {
    case type, file, length, newName, confidence, video, audio, language, notes, destination, label
}

/// The chosen sort column and direction, stored as JSON in the user defaults.
public struct TableSort: Codable, Equatable, Sendable {
    public var column: SortColumn
    public var ascending: Bool

    public init(column: SortColumn, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }

    /// File name, ascending: the order before sorting existed.
    public static let standard = TableSort(column: .file, ascending: true)
}

/// One part of a sort key. A missing value (nil or empty text) always sorts last, in either direction.
public enum SortValue: Equatable, Sendable {
    case text(String?)
    case number(Double?)

    var isMissing: Bool {
        switch self {
        case .text(let value): return value?.isEmpty ?? true
        case .number(let value): return value == nil
        }
    }

    /// nil when both are equal or of different kinds.
    func compare(_ other: SortValue) -> ComparisonResult? {
        switch (self, other) {
        case let (.text(a), .text(b)):
            let result = (a ?? "").localizedStandardCompare(b ?? "")
            return result == .orderedSame ? nil : result
        case let (.number(a), .number(b)):
            guard let a, let b, a != b else { return nil }
            return a < b ? .orderedAscending : .orderedDescending
        default:
            return nil
        }
    }
}

public enum TableSorting {
    /// Sorts items by their keys (compared part by part), then by file name so the order stays stable.
    /// Missing values go to the end, whichever the direction.
    public static func sorted<Item>(_ items: [Item], ascending: Bool,
                                    key: (Item) -> [SortValue], fileName: (Item) -> String) -> [Item] {
        let keyed = items.map { (item: $0, key: key($0), name: fileName($0)) }
        return keyed.sorted { lhs, rhs in
            for (a, b) in zip(lhs.key, rhs.key) {
                if a.isMissing != b.isMissing { return b.isMissing }
                if a.isMissing { continue }
                if let result = a.compare(b) {
                    return ascending ? result == .orderedAscending : result == .orderedDescending
                }
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }.map(\.item)
    }

    /// 1080 from "1080p", 2160 from "2160p", nil without leading digits.
    public static func resolutionNumber(_ text: String?) -> Double? {
        guard let text else { return nil }
        let digits = text.prefix { $0.isNumber }
        return Double(digits)
    }
}
