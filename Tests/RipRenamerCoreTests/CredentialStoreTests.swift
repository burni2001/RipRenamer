import Foundation
import Testing
@testable import RipRenamerCore

@Suite struct CredentialStoreTests {
    private func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("riprenamer-test-\(UUID().uuidString)", isDirectory: true)
    }

    private func mode(_ url: URL) throws -> Int {
        let value = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        return (value?.intValue ?? 0) & 0o777
    }

    @Test func missingFileLoadsNil() {
        let store = CredentialStore(directory: tempDirectory())
        #expect(store.load() == nil)
        #expect(!store.exists)
    }

    @Test func roundTrip() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CredentialStore(directory: dir)
        try store.save(.init(tmdb: "tmdb-key", tvdb: "tvdb-key"))
        #expect(store.load() == .init(tmdb: "tmdb-key", tvdb: "tvdb-key"))
        try store.save(.init(tmdb: "", tvdb: "new"))
        #expect(store.load() == .init(tmdb: "", tvdb: "new"))
    }

    @Test func permissionsAreOwnerOnly() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CredentialStore(directory: dir)
        try store.save(.init(tmdb: "a", tvdb: "b"))
        #expect(try mode(dir) == 0o700)
        #expect(try mode(store.fileURL) == 0o600)
        try store.save(.init(tmdb: "c", tvdb: "d"))
        #expect(try mode(store.fileURL) == 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(leftovers == ["credentials.json"])
    }
}
