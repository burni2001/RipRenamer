import Foundation

/// API keys stored in a JSON file that only the current user can read
/// (folder mode 0700, file mode 0600). Keys are never logged.
public struct CredentialStore {
    public struct Keys: Codable, Equatable {
        public var tmdb: String
        public var tvdb: String
        public init(tmdb: String = "", tvdb: String = "") {
            self.tmdb = tmdb
            self.tvdb = tvdb
        }
    }

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// ~/Library/Application Support/RipRenamer
    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RipRenamer", isDirectory: true)
    }

    public var fileURL: URL { directory.appendingPathComponent("credentials.json") }

    public var exists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    /// nil when there is no readable file yet.
    public func load() -> Keys? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(Keys.self, from: data)
    }

    /// Writes atomically: a 0600 temp file in the same folder replaces the old file.
    public func save(_ keys: Keys) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let data = try JSONEncoder().encode(keys)
        let temp = directory.appendingPathComponent(".credentials-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if rename(temp.path, fileURL.path) != 0 {
            try? fm.removeItem(at: temp)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
