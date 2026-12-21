import SwiftUI
import AppKit
import RipRenamerCore

/// Tells the menu commands that the "Rename Library" window is the active one.
struct LibraryWindowFocusKey: FocusedValueKey { typealias Value = Bool }

extension FocusedValues {
    var libraryWindowActive: Bool? {
        get { self[LibraryWindowFocusKey.self] }
        set { self[LibraryWindowFocusKey.self] = newValue }
    }
}

/// Window for renaming movies that are already in the library.
struct LibraryView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScanModel.self) private var scanModel
    @State private var model = LibraryModel.shared
    @State private var confirmRename = false
    /// Empty: the order the folders were found in.
    @State private var movieSort: [LibraryColumnComparator<LibraryMovie>] = []
    @State private var entrySort: [LibraryColumnComparator<LibraryEntry>] = []
    @AppStorage("librarySort") private var sortJSON = ""

    private var sort: (column: LibrarySortColumn, ascending: Bool)? {
        model.mode == .movies ? movieSort.first.map { ($0.column, $0.order == .forward) }
                              : entrySort.first.map { ($0.column, $0.order == .forward) }
    }

    /// One sort for both tables, remembered between launches.
    private func saveSort(_ column: LibrarySortColumn?, forward: Bool) {
        let state = column.map { TableSortState(column: $0, ascending: forward) }
        sortJSON = state.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if let column {
            let order: SortOrder = forward ? .forward : .reverse
            if movieSort.first?.column != column || movieSort.first?.order != order { movieSort = [.init(column: column, order: order)] }
            if entrySort.first?.column != column || entrySort.first?.order != order { entrySort = [.init(column: column, order: order)] }
        }
    }

    private var sortedMovies: [LibraryMovie] {
        guard let sort else { return model.visibleMovies }
        return TableSorting.sorted(model.visibleMovies, ascending: sort.ascending,
                                   key: { sort.column.key($0) }, fileName: { $0.video.lastPathComponent })
    }

    private var sortedEntries: [LibraryEntry] {
        guard let sort else { return model.visibleEntries }
        return TableSorting.sorted(model.visibleEntries, ascending: sort.ascending,
                                   key: { sort.column.key($0) }, fileName: { $0.url.path })
    }

    private var headerCheckbox: some View {
        HeaderCheckbox(state: model.checkAllState, enabled: !model.isEmpty) { model.setAllIncluded($0) }
            .frame(width: 0, height: 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                Banner(text: message, style: .warning) { model.errorMessage = nil }
            }
            if let message = model.infoMessage {
                Banner(text: message, style: .info) { model.infoMessage = nil }
            }
            if model.mode == .series { seriesTable } else { table }
            bottomBar
        }
        .toolbar { toolbar }
        .focusedSceneValue(\.libraryWindowActive, true)
        .navigationTitle(model.root.map { "Rename Library – \($0.lastPathComponent)" } ?? "Rename Library")
        .confirmationDialog(model.mode == .movies ? "Rename the checked movies?" : "Rename the checked series, seasons and episodes?", isPresented: $confirmRename) {
            Button("Rename") { Task { await model.apply(settings: settings) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(model.fileCount) files and \(model.folderCount) folders will be renamed. Nothing is moved to another volume; Undo restores the old names.")
        }
        .onChange(of: movieSort) { saveSort(movieSort.first?.column, forward: movieSort.first?.order != .reverse) }
        .onChange(of: entrySort) { saveSort(entrySort.first?.column, forward: entrySort.first?.order != .reverse) }
        .onAppear {
            if let data = sortJSON.data(using: .utf8), let saved = try? JSONDecoder().decode(TableSortState.self, from: data) {
                let order: SortOrder = saved.ascending ? .forward : .reverse
                movieSort = [.init(column: saved.column, order: order)]
                entrySort = [.init(column: saved.column, order: order)]
            }
            model.onJournalChange = { [scanModel, model] in
                scanModel.canUndo = model.renamer.lastUndoable() != nil
            }
        }
    }

    private var table: some View {
        Table(sortedMovies, selection: $model.selection, sortOrder: $movieSort) {
            TableColumn("") { (movie: LibraryMovie) in
                Toggle("", isOn: Binding(get: { movie.willRename },
                                         set: { model.setIncluded($0, for: movie.id) }))
                    .labelsHidden()
                    .disabled(![.rename, .check].contains(movie.status) || model.pending.contains(movie.id))
            }
            .width(24)
            TableColumn("Status", sortUsing: LibraryColumnComparator<LibraryMovie>(column: .status)) { (movie: LibraryMovie) in
                if model.pending.contains(movie.id) {
                    Text("Looking up…").foregroundStyle(.secondary)
                } else {
                    StatusBadge(status: movie.status)
                }
            }
                .width(min: 70, ideal: 80)
            TableColumn("Current Name", sortUsing: LibraryColumnComparator<LibraryMovie>(column: .current)) { (movie: LibraryMovie) in
                VStack(alignment: .leading, spacing: 1) {
                    Text(movie.video.lastPathComponent)
                    if let folder = movie.folderOperation?.source ?? movie.folder {
                        Text(folder.lastPathComponent + "/").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .help(movie.video.path)
            }
            .width(min: 200, ideal: 340)
            TableColumn("New Name", sortUsing: LibraryColumnComparator<LibraryMovie>(column: .new)) { (movie: LibraryMovie) in
                VStack(alignment: .leading, spacing: 1) {
                    if let name = movie.newFileName, name != movie.video.lastPathComponent {
                        ChangedName(old: movie.video.lastPathComponent, new: name)
                    } else {
                        Text(movie.newFileName ?? "–").foregroundStyle(.secondary)
                    }
                    if let op = movie.folderOperation {
                        ChangedName(old: op.source.lastPathComponent, new: op.destination.lastPathComponent, suffix: "/")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .help(movie.newFileName ?? "")
            }
            .width(min: 200, ideal: 380)
            TableColumn("Confidence", sortUsing: LibraryColumnComparator<LibraryMovie>(column: .confidence)) { (movie: LibraryMovie) in
                if movie.selected != nil {
                    Text("\(Int((movie.confidence * 100).rounded())) %").monospacedDigit()
                        .foregroundStyle(movie.confidence >= Classifier.askThreshold ? Color.primary : Color.orange)
                } else {
                    Text("–").foregroundStyle(.secondary)
                }
            }
            .width(min: 50, ideal: 70)
            TableColumn("Notes", sortUsing: LibraryColumnComparator<LibraryMovie>(column: .notes)) { (movie: LibraryMovie) in
                Text(movie.problems.joined(separator: "; "))
                    .foregroundStyle(movie.status == .conflict ? Color.red : Color.secondary)
                    .help(movie.problems.joined(separator: "\n"))
            }
            .width(min: 120, ideal: 260)
        }
        .contextMenu(forSelectionType: URL.self) { ids in
            contextMenu(ids)
        } primaryAction: { ids in
            NSWorkspace.shared.activateFileViewerSelecting(Array(ids))
        }
        .background(headerCheckbox)
        .overlay {
            if model.isEmpty && !model.isWorking {
                ContentUnavailableView {
                    Label("No Library Folder", systemImage: "books.vertical")
                } description: {
                    Text("Choose a movie or series library, one movie, one series or one season. Nothing is renamed until you press Rename.")
                } actions: {
                    Button("Choose Folder…") { model.chooseFolder(settings: settings) }
                }
            }
        }
    }

    private var seriesTable: some View {
        Table(sortedEntries, selection: $model.selection, sortOrder: $entrySort) {
            TableColumn("") { (entry: LibraryEntry) in
                Toggle("", isOn: Binding(get: { entry.willRename },
                                         set: { model.setIncluded($0, for: entry.id) }))
                    .labelsHidden()
                    .disabled(![.rename, .check].contains(entry.status) || model.pending.contains(entry.id))
            }
            .width(24)
            TableColumn("Status", sortUsing: LibraryColumnComparator<LibraryEntry>(column: .status)) { (entry: LibraryEntry) in
                if model.pending.contains(entry.id) {
                    Text("Looking up…").foregroundStyle(.secondary)
                } else {
                    StatusBadge(status: entry.status)
                }
            }
            .width(min: 70, ideal: 80)
            TableColumn("Current Name", sortUsing: LibraryColumnComparator<LibraryEntry>(column: .current)) { (entry: LibraryEntry) in
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.url.lastPathComponent)
                        if entry.kind != .series {
                            Text(LibraryRenamer.relativePath(entry.url.deletingLastPathComponent(),
                                                              to: entry.seriesFolder.deletingLastPathComponent()) + "/")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: entry.kind == .episode ? "film" : (entry.kind == .season ? "folder" : "tv"))
                        .foregroundStyle(.secondary)
                }
                .help(entry.url.path)
            }
            .width(min: 220, ideal: 360)
            TableColumn("New Name", sortUsing: LibraryColumnComparator<LibraryEntry>(column: .new)) { (entry: LibraryEntry) in
                Group {
                    if let name = entry.newName, name != entry.url.lastPathComponent {
                        ChangedName(old: entry.url.lastPathComponent, new: name)
                    } else {
                        Text(entry.newName ?? "–").foregroundStyle(.secondary)
                    }
                }
                .help(entry.newName ?? "")
            }
            .width(min: 200, ideal: 400)
            TableColumn("Confidence", sortUsing: LibraryColumnComparator<LibraryEntry>(column: .confidence)) { (entry: LibraryEntry) in
                if entry.kind != .season, entry.confidence > 0 {
                    Text("\(Int((entry.confidence * 100).rounded())) %").monospacedDigit()
                        .foregroundStyle(entry.confidence >= Classifier.askThreshold ? Color.primary : Color.orange)
                } else {
                    Text("–").foregroundStyle(.secondary)
                }
            }
            .width(min: 50, ideal: 70)
            TableColumn("Notes", sortUsing: LibraryColumnComparator<LibraryEntry>(column: .notes)) { (entry: LibraryEntry) in
                Text(entry.problems.joined(separator: "; "))
                    .foregroundStyle(entry.status == .conflict ? Color.red : Color.secondary)
                    .help(entry.problems.joined(separator: "\n"))
            }
            .width(min: 120, ideal: 260)
        }
        .contextMenu(forSelectionType: URL.self) { ids in
            contextMenu(ids)
        } primaryAction: { ids in
            NSWorkspace.shared.activateFileViewerSelecting(Array(ids))
        }
        .background(headerCheckbox)
        .sheet(item: Binding(get: { model.pendingSeriesChoices.first.map(PendingFolder.init) }, set: { _ in })) {
            LibrarySeriesChoiceSheet(folder: $0.id)
        }
    }

    @ViewBuilder
    private func contextMenu(_ ids: Set<URL>) -> some View {
        if ids.count == 1, let id = ids.first, let movie = model.movies.first(where: { $0.id == id }) {
            let others = movie.candidates.filter { $0.id != movie.selectedID }
            Menu("Use Other TMDB Movie") {
                ForEach(others) { candidate in
                    Button(candidate.title + (candidate.year.map { " (\($0))" } ?? "")
                           + " – TMDB \(candidate.id)") {
                        model.choose(candidate, for: id, settings: settings)
                    }
                }
            }
            .disabled(others.isEmpty)
            Button("Enter TMDB ID…") { askForTMDBID(for: id) }
            Divider()
        }
        if model.mode == .series, let show = seriesOf(ids) {
            Button("Choose Series…") { model.pendingSeriesChoices.append(show.folder) }
                .disabled(show.candidates.count < 2)
            Button("Enter TheTVDB ID…") { askForTVDBID(for: show.folder) }
            Menu("Episode Title Language") {
                Toggle("Automatic (from Audio)", isOn: Binding(
                    get: { show.titleLanguage == nil },
                    set: { _ in Task { await model.setTitleLanguage(nil, for: show.folder, settings: settings) } }))
                Divider()
                ForEach(SeriesMatcher.titleLanguages, id: \.code) { language in
                    Toggle(language.name, isOn: Binding(
                        get: { show.titleLanguage == language.code },
                        set: { _ in Task { await model.setTitleLanguage(language.code, for: show.folder, settings: settings) } }))
                }
            }
            .disabled(show.selectedID == nil)
            Divider()
        }
        let chosenSources = model.sources(of: ids, settings: settings)
        Menu("Source") {
            ForEach(Self.sources, id: \.self) { source in
                Toggle(source.replacingOccurrences(of: ".", with: " "), isOn: Binding(
                    get: { !chosenSources.isEmpty && chosenSources.allSatisfy { $0.source == source } },
                    set: { _ in model.setSource(source, for: ids, settings: settings) }))
            }
            Button("Custom…") { askForSource(ids, current: chosenSources.first?.source) }
            Toggle("None", isOn: Binding(
                get: { !chosenSources.isEmpty && chosenSources.allSatisfy { $0.source == "" } },
                set: { _ in model.removeSource(for: ids, settings: settings) }))
            Divider()
            Toggle("REMUX", isOn: Binding(
                get: { !chosenSources.isEmpty && chosenSources.allSatisfy(\.remux) },
                set: { model.setRemux($0, for: ids, settings: settings) }))
            Divider()
            Button("Automatic (from Old Name)") { model.setSource(nil, for: ids, settings: settings) }
        }
        .disabled(chosenSources.isEmpty)
        let chosen = model.movies.filter { ids.contains($0.id) }
        if model.mode == .movies {
        Menu("Edition") {
            Button("Edit…") { askForEdition(ids, current: chosen.first?.effectiveEdition) }
            let recent = model.recentEditions
            if !recent.isEmpty {
                Divider()
                ForEach(recent, id: \.self) { text in
                    Button(text) { model.setEdition(text, for: ids, settings: settings) }
                }
            }
            Divider()
            Button("Remove Edition") { model.setEdition("", for: ids, settings: settings) }
            Button("Automatic (from Old Name)") { model.setEdition(nil, for: ids, settings: settings) }
        }
        .disabled(chosen.isEmpty)
        }
        let chosenTags = model.tags(of: ids)
        Menu("Release Tag") {
            tagToggle("Automatic", nil, chosenTags, ids)
            tagToggle(settings.releaseTag.isEmpty ? "Use My Tag" : "Use My Tag (\(settings.releaseTag))", .mine, chosenTags, ids)
            tagToggle("Keep Original", .keepOriginal, chosenTags, ids)
            tagToggle("None", .noTag, chosenTags, ids)
            Divider()
            let customs = chosenTags.compactMap { tag -> String? in
                if case .custom(let text) = tag { return text } else { return nil }
            }
            let allCustom = !chosenTags.isEmpty && customs.count == chosenTags.count
            let sameCustom = allCustom && Set(customs).count == 1 ? customs.first : nil
            Toggle(sameCustom.map { "Custom (\($0))…" } ?? "Custom…", isOn: Binding(
                get: { allCustom },
                set: { _ in askForTag(ids, current: sameCustom) }))
        }
        .disabled(chosenTags.isEmpty)
        Divider()
        Button("Check All") { model.setAllIncluded(true) }
            .disabled(model.isEmpty)
        Button("Uncheck All") { model.setAllIncluded(false) }
            .disabled(model.isEmpty)
        Divider()
        let allSkipped = !ids.isEmpty && ids.allSatisfy { model.isSkipped($0) }
        Button(allSkipped ? "Don't Skip" : "Skip") { model.setSkipped(!allSkipped, for: ids, settings: settings) }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(ids)) }
    }

    /// The one series all chosen rows belong to.
    private func seriesOf(_ ids: Set<URL>) -> LibrarySeries? {
        let folders = Set(model.entries.filter { ids.contains($0.id) }.map { LibraryRenamer.key($0.seriesFolder) })
        guard folders.count == 1, let key = folders.first else { return nil }
        return model.series.first { LibraryRenamer.key($0.folder) == key }
    }

    private func askForTVDBID(for folder: URL) {
        guard let text = ask("Enter TheTVDB ID", info: "The number of the series on thetvdb.com, e.g. 78804 for Doctor Who (2005).",
                             value: ""), let number = Int(text.filter(\.isNumber)), number > 0 else { return }
        Task { await model.useTVDBID(number, for: folder, settings: settings) }
    }

    static let sources = ["BluRay", "UHD.BluRay", "DVD", "HD.DVD", "WEB-DL", "WEBRip", "HDTV", "VHS", "LaserDisc"]

    /// Text prompt with an optional list to pick from; nil when cancelled.
    private func ask(_ title: String, info: String, value: String, choices: [String] = []) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        let field: NSTextField
        if choices.isEmpty {
            field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        } else {
            let combo = NSComboBox(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
            combo.addItems(withObjectValues: choices)
            combo.completes = true
            field = combo
        }
        field.stringValue = value
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func askForSource(_ ids: Set<URL>, current: String?) {
        guard let text = ask("Custom Source", info: "For example HD DVD, VHS or LaserDisc. Spaces become dots in the name.",
                             value: current?.replacingOccurrences(of: ".", with: " ") ?? ""),
              !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.setSource(text, for: ids, settings: settings)
    }

    private func tagToggle(_ title: String, _ choice: ReleaseTagChoice?, _ chosen: [ReleaseTagChoice?],
                           _ ids: Set<URL>) -> some View {
        Toggle(title, isOn: Binding(
            get: { !chosen.isEmpty && chosen.allSatisfy { $0 == choice } },
            set: { _ in model.setTag(choice, for: ids, settings: settings) }))
    }

    private func askForTag(_ ids: Set<URL>, current: String?) {
        guard let text = ask("Custom Release Tag", info: "Letters and digits only, e.g. SPARKS. It is added after a dash.",
                             value: current ?? "") else { return }
        guard let tag = SceneNameBuilder.validTag(text) else {
            model.errorMessage = "\"\(text)\" is not a valid release tag: use letters and digits only."
            return
        }
        model.setTag(.custom(tag), for: ids, settings: settings)
    }

    private func askForEdition(_ ids: Set<URL>, current: String?) {
        guard let text = ask("Edition", info: "Words after the year, e.g. Grindhouse, Special Edition or 35mm Scan. "
                             + "Several are fine. Leave empty to remove the edition.",
                             value: current?.replacingOccurrences(of: ".", with: " ") ?? "",
                             choices: model.recentEditions) else { return }
        model.setEdition(text, for: ids, settings: settings)
    }

    private func askForTMDBID(for id: URL) {
        let alert = NSAlert()
        alert.messageText = "Enter TMDB ID"
        alert.informativeText = "The number from the movie's address on themoviedb.org, e.g. 603 for The Matrix."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Use")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let digits = field.stringValue.filter(\.isNumber)
        guard let number = Int(digits), number > 0 else {
            model.errorMessage = "\"\(field.stringValue)\" is no TMDB ID."
            return
        }
        Task { await model.useTMDBID(number, for: id, settings: settings) }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Toggle("Show changes only", isOn: $model.showChangesOnly)
                .toggleStyle(.checkbox)
            Spacer()
            if model.isWorking {
                ProgressView().controlSize(.small)
                Text(model.progress.total > 0 ? "Reading \(model.progress.done) of \(model.progress.total) " + (model.mode == .movies ? "movies…" : "episodes…") : "Working…")
                    .foregroundStyle(.secondary)
            } else if !model.isEmpty {
                let statuses = model.mode == .movies ? model.movies.map(\.status) : model.entries.map(\.status)
                let counts = Dictionary(grouping: statuses, by: { $0 }).mapValues(\.count)
                Text((model.mode == .movies ? "\(model.movies.count) movies" : "\(model.series.count) series, \(model.entries.count) rows")
                     + " · \(counts[.rename] ?? 0) rename · \(counts[.check] ?? 0) check · "
                     + "\(counts[.conflict] ?? 0) conflict · \(counts[.unchanged] ?? 0) unchanged")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var renameDisabledReason: String? {
        if model.isWorking { return "Wait until the current step is finished" }
        if model.isEmpty { return "Choose a folder first" }
        if model.operations.isEmpty { return "Nothing to rename: check at least one row" }
        return nil
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.chooseFolder(settings: settings)
            } label: {
                ActionIcon(title: "Folder", icon: "folder")
            }
            .disabled(model.isWorking)
            .help("Choose a movie or series library, one movie, one series or one season")

            Button {
                if model.isWorking { model.stop() } else { model.rescan(settings: settings) }
            } label: {
                ActionIcon(title: model.isWorking ? "Stop" : "Rescan", icon: model.isWorking ? "stop.fill" : "arrow.clockwise")
            }
            .disabled(model.root == nil)
            .keyboardShortcut(model.isWorking ? KeyboardShortcut(".", modifiers: .command) : nil)
            .help(model.isWorking ? "Stop reading (⌘.)" : "Read the folder and look up movies and series again")
        }
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                Task { await model.undo(settings: settings) }
            } label: {
                ActionIcon(title: "Undo", icon: "arrow.uturn.backward")
            }
            .disabled(!model.canUndo || model.isWorking)
            .help(model.canUndo ? "Undo the last library rename" : "Nothing to undo")

            Button {
                model.copyReport()
            } label: {
                ActionIcon(title: "Report", icon: "doc.on.clipboard")
            }
            .disabled(model.isEmpty)
            .help("Copy the preview (old name, new name, status) as text (⇧⌘C)")
        }
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
        ToolbarItem(placement: .primaryAction) {
            Button {
                confirmRename = true
            } label: {
                ActionIcon(title: "Rename", icon: "checkmark.circle.fill")
            }
            .disabled(renameDisabledReason != nil)
            .modifier(ProminentGlass(active: renameDisabledReason == nil))
            .help(renameDisabledReason ?? "Rename the checked rows")
        }
    }
}

private struct PendingFolder: Identifiable { let id: URL }

/// Sorting is done by `TableSorting` (missing values last, stable by name); this only carries the column.
struct LibraryColumnComparator<Row>: SortComparator, Hashable {
    var column: LibrarySortColumn
    var order: SortOrder = .forward

    func compare(_ lhs: Row, _ rhs: Row) -> ComparisonResult { .orderedSame }
}

private struct TableSortState: Codable {
    var column: LibrarySortColumn
    var ascending: Bool
}

/// Asks which TheTVDB series a library folder is, when the search found several.
private struct LibrarySeriesChoiceSheet: View {
    @Environment(AppSettings.self) private var settings
    let folder: URL
    @State private var selection: Int?

    var body: some View {
        let model = LibraryModel.shared
        let show = model.series.first { $0.id == folder }
        VStack(alignment: .leading, spacing: 12) {
            Text("Which series is \"\(folder.lastPathComponent)\"?").font(.title2.bold())
            Text("Several series on TheTVDB fit this folder. Your choice is remembered for this name.")
                .foregroundStyle(.secondary)
            List(show?.candidates ?? [], selection: $selection) { candidate in
                CandidateRow(candidate: candidate, inLibrary: false).tag(candidate.id)
            }
            .listStyle(.bordered)
            .frame(minHeight: 320)
            HStack {
                if let selection {
                    Link("Open on TheTVDB", destination: URL(string: "https://thetvdb.com/dereferrer/series/\(selection)")!)
                }
                Spacer()
                Button("Skip") { model.skipSeriesChoice(folder, settings: settings) }
                    .keyboardShortcut(.cancelAction)
                Button("Use This Series") {
                    guard let selection, let candidate = show?.candidates.first(where: { $0.id == selection }) else { return }
                    Task { await model.chooseSeries(candidate, for: folder, settings: settings) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
        .onAppear { selection = show?.selectedID ?? show?.candidates.first?.id }
    }
}

private struct StatusBadge: View {
    let status: LibraryMovie.Status

    var body: some View {
        let (text, color): (String, Color) = switch status {
        case .rename: ("Rename", .green)
        case .check: ("Check", .orange)
        case .conflict: ("Conflict", .red)
        case .unchanged: ("Unchanged", .secondary)
        case .skipped: ("Skipped", .secondary)
        }
        Text(text).foregroundStyle(color)
    }
}

/// A new name with the parts that differ from the old name in red.
struct ChangedName: View {
    let old: String
    let new: String
    var suffix = ""

    var body: some View {
        Text(attributed)
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        for segment in NameDiff.segments(old: old, new: new) {
            var part = AttributedString(segment.text)
            if segment.changed { part.foregroundColor = .red }
            result += part
        }
        result += AttributedString(suffix)
        return result
    }
}
