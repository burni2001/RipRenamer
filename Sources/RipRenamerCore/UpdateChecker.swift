import Foundation

/// Dotted version number such as "0.2.0". A leading "v" is ignored.
public struct AppVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    public init?(_ text: String) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        // Drop a pre-release or build suffix like "-beta.1" or "+3".
        if let cut = s.firstIndex(where: { $0 == "-" || $0 == "+" }) { s = String(s[..<cut]) }
        let numbers = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !numbers.isEmpty, numbers.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        parts = numbers.map { $0! }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.parts.count, b.parts.count)
        for i in 0..<n {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
}

/// A GitHub release that carries the app zip.
public struct ReleaseInfo: Equatable, Sendable {
    public let version: AppVersion
    public let notes: String
    public let downloadURL: URL
    public let pageURL: URL?
}

public enum UpdateChecker {
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/burni2001/RipRenamer/releases/latest")!
    public static let assetName = "RipRenamer.zip"

    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        let tag_name: String
        let body: String?
        let html_url: String?
        let assets: [Asset]?
    }

    /// Reads the GitHub "latest release" JSON. Returns nil if it has no valid tag or no zip asset.
    public static func parseRelease(_ data: Data) -> ReleaseInfo? {
        guard let p = try? JSONDecoder().decode(Payload.self, from: data),
              let version = AppVersion(p.tag_name),
              let asset = p.assets?.first(where: { $0.name == assetName }),
              let url = URL(string: asset.browser_download_url) else { return nil }
        return ReleaseInfo(version: version,
                           notes: (p.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                           downloadURL: url,
                           pageURL: p.html_url.flatMap(URL.init(string:)))
    }

    /// The release if it is newer than the running version.
    public static func newer(than current: AppVersion, release: ReleaseInfo?) -> ReleaseInfo? {
        guard let release, release.version > current else { return nil }
        return release
    }

    public enum Failure: Error, LocalizedError {
        case offline, noRelease, badResponse
        public var errorDescription: String? {
            switch self {
            case .offline: "No connection to GitHub. Check your network and try again."
            case .noRelease: "No release found yet."
            case .badResponse: "GitHub sent an unexpected answer."
            }
        }
    }

    /// Fetches the latest release from GitHub.
    public static func fetchLatest(session: URLSession = .shared) async throws -> ReleaseInfo {
        var request = URLRequest(url: latestReleaseURL, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { throw Failure.offline }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { throw Failure.noRelease }
            guard (200..<300).contains(http.statusCode) else { throw Failure.badResponse }
        }
        guard let release = parseRelease(data) else { throw Failure.badResponse }
        return release
    }
}
