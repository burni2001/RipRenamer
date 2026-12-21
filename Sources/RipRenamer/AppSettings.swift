import Foundation
import Observation
import RipRenamerCore

/// User settings, stored in UserDefaults. API keys live in a protected file (CredentialStore).
@Observable
final class AppSettings {
    private let defaults: UserDefaults
    private let credentials: CredentialStore

    var inboxFolder: String { didSet { defaults.set(inboxFolder, forKey: Keys.inbox) } }
    var movieFolders: [String] { didSet { defaults.set(movieFolders, forKey: Keys.movies) } }
    var seriesFolders: [String] { didSet { defaults.set(seriesFolders, forKey: Keys.series) } }
    var ffprobePath: String { didSet { defaults.set(ffprobePath, forKey: Keys.ffprobe) } }
    var compareStills: Bool { didSet { defaults.set(compareStills, forKey: Keys.compareStills) } }
    var episodeOrder: EpisodeOrder { didSet { defaults.set(episodeOrder.rawValue, forKey: Keys.order) } }
    /// Season and episode numbers as on TMDB (a common episode source of media servers) instead of TheTVDB.
    var numberByTMDB: Bool { didSet { defaults.set(numberByTMDB, forKey: Keys.numberByTMDB) } }
    /// TheTVDB series the user picked per search text, e.g. "doctor who" → 78804.
    var seriesChoices: [String: Int] { didSet { defaults.set(seriesChoices, forKey: Keys.seriesChoices) } }

    /// The series chosen for this name, whichever disc or season of it the name came from.
    func rememberedSeries(for name: String) -> Int? {
        seriesChoices[SeriesKey.make(name)] ?? seriesChoices[name.lowercased()]
    }

    func rememberSeries(_ id: Int, for name: String) {
        seriesChoices[name.lowercased()] = nil
        seriesChoices[SeriesKey.make(name)] = id
    }

    /// Episode title language chosen per series (TheTVDB ID as text → "eng" or "deu"). Missing: by audio.
    var seriesTitleLanguages: [String: String] { didSet { defaults.set(seriesTitleLanguages, forKey: Keys.seriesTitleLanguages) } }

    func titleLanguage(forSeries id: Int) -> String? { seriesTitleLanguages[String(id)] }

    func setTitleLanguage(_ code: String?, forSeries id: Int) { seriesTitleLanguages[String(id)] = code }

    /// If set, the library test draws its seasons only from this series (e.g. "Futurama").
    var benchmarkSeries: String { didSet { defaults.set(benchmarkSeries, forKey: Keys.benchmarkSeries) } }
    /// Episode order found per series (TheTVDB ID as text → "default" or "dvd").
    var seriesOrders: [String: String] { didSet { defaults.set(seriesOrders, forKey: Keys.seriesOrders) } }

    /// Apply moves renamed files into the library (otherwise they are only renamed where they are).
    var moveToLibrary: Bool { didSet { defaults.set(moveToLibrary, forKey: Keys.moveToLibrary) } }
    /// Series root that gets new series folders. Empty: the root with the most free space.
    var newSeriesRoot: String { didSet { defaults.set(newSeriesRoot, forKey: Keys.newSeriesRoot) } }
    /// Look for a new release at most once a day when the app starts.
    /// Scan the inbox folder when the app starts.
    var scanAtLaunch: Bool { didSet { defaults.set(scanAtLaunch, forKey: Keys.scanAtLaunch) } }
    var autoCheckUpdates: Bool { didSet { defaults.set(autoCheckUpdates, forKey: Keys.autoUpdates) } }
    var lastUpdateCheck: Date? { didSet { defaults.set(lastUpdateCheck, forKey: Keys.lastUpdateCheck) } }

    /// Release group tag in scene names ("-boe"), as typed; `releaseTag` is the valid value to use.
    var releaseTagInput: String { didSet { defaults.set(releaseTagInput, forKey: Keys.releaseTag) } }
    var releaseTag: String { SceneNameBuilder.validTag(releaseTagInput) ?? SceneNameBuilder.defaultTag }

    /// Which optional parts new scene names contain.
    var sceneOptions: SceneNameOptions { didSet { saveSceneOptions() } }

    private func saveSceneOptions() {
        if let data = try? JSONEncoder().encode(sceneOptions) { defaults.set(data, forKey: Keys.sceneOptions) }
    }

    var tmdbKey: String { didSet { saveKeys() } }
    var tvdbKey: String { didSet { saveKeys() } }

    private func saveKeys() {
        try? credentials.save(.init(tmdb: tmdbKey, tvdb: tvdbKey))
    }

    init(defaults: UserDefaults = .standard,
         credentials: CredentialStore = CredentialStore(directory: CredentialStore.defaultDirectory)) {
        self.defaults = defaults
        self.credentials = credentials
        inboxFolder = defaults.string(forKey: Keys.inbox) ?? "/Volumes/Medien3/Rips"
        movieFolders = defaults.stringArray(forKey: Keys.movies) ?? ["/Volumes/Medien2/Filme"]
        seriesFolders = defaults.stringArray(forKey: Keys.series)
            ?? ["/Volumes/Medien/Serien", "/Volumes/Medien3/Serien"]
        ffprobePath = defaults.string(forKey: Keys.ffprobe) ?? ""
        compareStills = defaults.object(forKey: Keys.compareStills) as? Bool ?? false
        numberByTMDB = defaults.object(forKey: Keys.numberByTMDB) as? Bool ?? false
        episodeOrder = EpisodeOrder(rawValue: defaults.string(forKey: Keys.order) ?? "") ?? .auto
        seriesChoices = defaults.dictionary(forKey: Keys.seriesChoices) as? [String: Int] ?? [:]
        seriesTitleLanguages = defaults.dictionary(forKey: Keys.seriesTitleLanguages) as? [String: String] ?? [:]
        benchmarkSeries = defaults.string(forKey: Keys.benchmarkSeries) ?? ""
        seriesOrders = defaults.dictionary(forKey: Keys.seriesOrders) as? [String: String] ?? [:]
        moveToLibrary = defaults.object(forKey: Keys.moveToLibrary) as? Bool ?? true
        newSeriesRoot = defaults.string(forKey: Keys.newSeriesRoot) ?? ""
        releaseTagInput = defaults.string(forKey: Keys.releaseTag) ?? SceneNameBuilder.defaultTag
        sceneOptions = defaults.data(forKey: Keys.sceneOptions).flatMap { try? JSONDecoder().decode(SceneNameOptions.self, from: $0) }
            ?? SceneNameOptions()
        scanAtLaunch = defaults.object(forKey: Keys.scanAtLaunch) as? Bool ?? true
        autoCheckUpdates = defaults.object(forKey: Keys.autoUpdates) as? Bool ?? true
        lastUpdateCheck = defaults.object(forKey: Keys.lastUpdateCheck) as? Date
        if let keys = credentials.load() {
            tmdbKey = keys.tmdb
            tvdbKey = keys.tvdb
        } else {
            // One-time migration: read the old Keychain entries (last prompt ever), store them in the
            // file, and never touch the Keychain again. The old entries stay where they are.
            let tmdb = Keychain.lookup(account: Keys.tmdbAccount)
            let tvdb = Keychain.lookup(account: Keys.tvdbAccount)
            tmdbKey = tmdb.value ?? ""
            tvdbKey = tvdb.value ?? ""
            // Only write the file (which ends the migration) when the Keychain answered clearly.
            // After a cancelled prompt it asks again at the next start.
            if tmdb.definite && tvdb.definite {
                try? credentials.save(.init(tmdb: tmdbKey, tvdb: tvdbKey))
            }
        }
    }

    private enum Keys {
        static let inbox = "inboxFolder"
        static let movies = "movieFolders"
        static let series = "seriesFolders"
        static let ffprobe = "ffprobePath"
        static let order = "episodeOrder"
        static let numberByTMDB = "numberByTMDB"
        static let compareStills = "compareStills"
        static let seriesChoices = "seriesChoices"
        static let seriesOrders = "seriesOrders"
        static let seriesTitleLanguages = "seriesTitleLanguages"
        static let benchmarkSeries = "benchmarkSeries"
        static let moveToLibrary = "moveToLibrary"
        static let newSeriesRoot = "newSeriesRoot"
        static let releaseTag = "releaseTag"
        static let sceneOptions = "sceneNameOptions"
        static let autoUpdates = "autoCheckUpdates"
        static let scanAtLaunch = "scanAtLaunch"
        static let lastUpdateCheck = "lastUpdateCheck"
        static let tmdbAccount = "tmdb-api-key"
        static let tvdbAccount = "tvdb-api-key"
    }
}
