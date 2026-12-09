import SwiftUI
import AppKit
import RipRenamerCore

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        TabView {
            Form {
                Section("Inbox") {
                    FolderField(title: "MakeMKV rips", path: $settings.inboxFolder)
                }
                Section("Library") {
                    FolderList(title: "Movies", paths: $settings.movieFolders)
                    FolderList(title: "Series", paths: $settings.seriesFolders)
                    Picker("New series go to", selection: $settings.newSeriesRoot) {
                        Text("Folder with the most free space").tag("")
                        ForEach(settings.seriesFolders, id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("Move renamed files into the library", isOn: $settings.moveToLibrary)
                    Text("Episodes go to the series folder and season folder that already exist, movies to the first Movies folder. Files are never overwritten.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Folders", systemImage: "folder") }

            Form {
                Section {
                    SecureField("TMDB API key", text: $settings.tmdbKey)
                } header: {
                    Text("TMDB (movies)")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("API key or API Read Access Token from themoviedb.org → Settings → API. Stored in your Application Support folder, readable only by you.")
                        Text(TMDB.attribution)
                        Link("themoviedb.org", destination: TMDB.website)
                    }
                }
                Section {
                    SecureField("TheTVDB API key", text: $settings.tvdbKey)
                } header: {
                    Text("TheTVDB (series)")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Free project key from thetvdb.com. Stored in your Application Support folder, readable only by you.")
                        TheTVDBAttribution()
                    }
                }
                Section {
                    Picker("Episode numbers from", selection: $settings.numberByTMDB) {
                        Text("TheTVDB").tag(false)
                        Text("TMDB").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Picker("Episode order", selection: $settings.episodeOrder) {
                        ForEach(EpisodeOrder.allCases) { order in
                            Text(order.title).tag(order)
                        }
                    }
                    .disabled(settings.numberByTMDB && !settings.tmdbKey.isEmpty)
                    TextField("Test only this series (optional)", text: $settings.benchmarkSeries, prompt: Text("e.g. Futurama"))
                    Toggle("Read credits and compare frames with episode stills", isOn: $settings.compareStills)
                    if !settings.seriesChoices.isEmpty {
                        LabeledContent("Remembered series", value: "\(settings.seriesChoices.count)")
                        Button("Forget Series Choices") { settings.seriesChoices = [:] }
                    }
                    if !settings.seriesOrders.isEmpty {
                        LabeledContent("Remembered episode orders", value: "\(settings.seriesOrders.count)")
                        Button("Forget Episode Orders") { settings.seriesOrders = [:] }
                    }
                } header: {
                    Text("Series")
                } footer: {
                    Text("Use the same source as Jellyfin's first episode metadata downloader. With TheTVDB, the episode order applies: Automatic looks at episode files already in your library and uses the numbering they follow (aired or DVD); otherwise pick the order you use in Jellyfin (Edit Metadata → Display Order). Comparing stills needs ffmpeg and takes about a minute per season.")
                }
                Section {
                    TextField("Release group tag", text: $settings.releaseTagInput, prompt: Text("boe"))
                    LabeledContent("Example") {
                        Text("Doctor.Who.2005.S01E01.Rose.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-\(settings.releaseTag)")
                            .font(.caption).textSelection(.enabled)
                    }
                } header: {
                    Text("Release names")
                } footer: {
                    if SceneNameBuilder.validTag(settings.releaseTagInput) == nil {
                        Text("Use letters and digits only, without the dash. Until then \"\(SceneNameBuilder.defaultTag)\" is used.")
                            .foregroundStyle(.red)
                    } else {
                        Text("The tag after the dash at the end of every new file and folder name.")
                    }
                }
                Section {
                    TextField("ffprobe path", text: $settings.ffprobePath, prompt: Text("Automatic"))
                    LabeledContent("Found", value: FFProbe.locate(override: settings.ffprobePath)?.executable.path
                                   ?? "Not found – run \"brew install ffmpeg\"")
                } header: {
                    Text("Tools")
                }
                Section {
                    Toggle("Check for updates automatically", isOn: $settings.autoCheckUpdates)
                    LabeledContent("Version", value: Updater.currentVersionText)
                } header: {
                    Text("Updates")
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Services", systemImage: "network") }
        }
        .frame(width: 580, height: 520)
    }
}

private struct FolderField: View {
    let title: String
    @Binding var path: String

    var body: some View {
        HStack {
            TextField(title, text: $path)
            Button("Choose…") {
                if let url = pickFolder(start: path) { path = url.path }
            }
        }
    }
}

private struct FolderList: View {
    let title: String
    @Binding var paths: [String]

    var body: some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            ForEach(paths.indices, id: \.self) { index in
                HStack {
                    Image(systemName: FileManager.default.fileExists(atPath: paths[index])
                          ? "checkmark.circle" : "exclamationmark.circle")
                        .foregroundStyle(FileManager.default.fileExists(atPath: paths[index]) ? .green : .orange)
                        .help(FileManager.default.fileExists(atPath: paths[index]) ? "Available" : "Not mounted")
                    Text(paths[index]).textSelection(.enabled)
                    Spacer()
                    Button {
                        paths.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button("Add Folder…") {
                if let url = pickFolder(start: paths.first ?? "/Volumes") { paths.append(url.path) }
            }
        }
    }
}

@MainActor
private func pickFolder(start: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.directoryURL = URL(fileURLWithPath: start)
    return panel.runModal() == .OK ? panel.url : nil
}


/// "Metadata provided by TheTVDB. …" with a link, as TheTVDB asks of apps using its free API.
struct TheTVDBAttribution: View {
    var body: some View {
        Link(TheTVDB.attribution, destination: TheTVDB.subscribe)
    }
}
