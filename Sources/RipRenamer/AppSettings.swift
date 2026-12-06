import Foundation
import Observation

/// User settings, stored in UserDefaults. API keys live in the Keychain instead.
@Observable
final class AppSettings {
    private let defaults: UserDefaults

    var inboxFolder: String { didSet { defaults.set(inboxFolder, forKey: Keys.inbox) } }
    var movieFolders: [String] { didSet { defaults.set(movieFolders, forKey: Keys.movies) } }
    var seriesFolders: [String] { didSet { defaults.set(seriesFolders, forKey: Keys.series) } }
    var ffprobePath: String { didSet { defaults.set(ffprobePath, forKey: Keys.ffprobe) } }

    var tmdbKey: String {
        didSet { Keychain.save(tmdbKey, account: Keys.tmdbAccount) }
    }
    var tvdbKey: String {
        didSet { Keychain.save(tvdbKey, account: Keys.tvdbAccount) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        inboxFolder = defaults.string(forKey: Keys.inbox) ?? "/Volumes/Medien3/Rips"
        movieFolders = defaults.stringArray(forKey: Keys.movies) ?? ["/Volumes/Medien2/Filme"]
        seriesFolders = defaults.stringArray(forKey: Keys.series)
            ?? ["/Volumes/Medien/Serien", "/Volumes/Medien3/Serien"]
        ffprobePath = defaults.string(forKey: Keys.ffprobe) ?? ""
        tmdbKey = Keychain.load(account: Keys.tmdbAccount) ?? ""
        tvdbKey = Keychain.load(account: Keys.tvdbAccount) ?? ""
    }

    private enum Keys {
        static let inbox = "inboxFolder"
        static let movies = "movieFolders"
        static let series = "seriesFolders"
        static let ffprobe = "ffprobePath"
        static let tmdbAccount = "tmdb-api-key"
        static let tvdbAccount = "tvdb-api-key"
    }
}
