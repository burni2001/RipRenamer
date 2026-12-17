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

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                Banner(text: message, style: .warning) { model.errorMessage = nil }
            }
            if let message = model.infoMessage {
                Banner(text: message, style: .info) { model.infoMessage = nil }
            }
            table
            bottomBar
        }
        .toolbar { toolbar }
        .focusedSceneValue(\.libraryWindowActive, true)
        .navigationTitle(model.root.map { "Rename Library – \($0.lastPathComponent)" } ?? "Rename Library")
        .confirmationDialog("Rename the checked movies?", isPresented: $confirmRename) {
            Button("Rename") { Task { await model.apply(settings: settings) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(model.fileCount) files and \(model.folderCount) folders will be renamed. Nothing is moved to another volume; Undo restores the old names.")
        }
        .onAppear {
            model.onJournalChange = { [scanModel, model] in
                scanModel.canUndo = model.renamer.lastUndoable() != nil
            }
        }
    }

    private var table: some View {
        Table(model.visibleMovies, selection: $model.selection) {
            TableColumn("") { (movie: LibraryMovie) in
                Toggle("", isOn: Binding(get: { movie.willRename },
                                         set: { model.setIncluded($0, for: movie.id) }))
                    .labelsHidden()
                    .disabled(![.rename, .check].contains(movie.status) || model.pending.contains(movie.id))
            }
            .width(24)
            TableColumn("Status") { (movie: LibraryMovie) in
                if model.pending.contains(movie.id) {
                    Text("Looking up…").foregroundStyle(.secondary)
                } else {
                    StatusBadge(status: movie.status)
                }
            }
                .width(min: 70, ideal: 80)
            TableColumn("Current Name") { (movie: LibraryMovie) in
                VStack(alignment: .leading, spacing: 1) {
                    Text(movie.video.lastPathComponent)
                    if let folder = movie.folderOperation?.source ?? movie.folder {
                        Text(folder.lastPathComponent + "/").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .help(movie.video.path)
            }
            .width(min: 200, ideal: 340)
            TableColumn("New Name") { (movie: LibraryMovie) in
                VStack(alignment: .leading, spacing: 1) {
                    Text(movie.newFileName ?? "–")
                        .foregroundStyle(movie.newFileName == movie.video.lastPathComponent ? Color.secondary : Color.primary)
                    if let op = movie.folderOperation {
                        Text(op.destination.lastPathComponent + "/").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .help(movie.newFileName ?? "")
            }
            .width(min: 200, ideal: 380)
            TableColumn("Confidence") { (movie: LibraryMovie) in
                if movie.selected != nil {
                    Text("\(Int((movie.confidence * 100).rounded())) %").monospacedDigit()
                        .foregroundStyle(movie.confidence >= Classifier.askThreshold ? Color.primary : Color.orange)
                } else {
                    Text("–").foregroundStyle(.secondary)
                }
            }
            .width(min: 50, ideal: 70)
            TableColumn("Notes") { (movie: LibraryMovie) in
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
        .overlay {
            if model.movies.isEmpty && !model.isWorking {
                ContentUnavailableView {
                    Label("No Library Folder", systemImage: "film.stack")
                } description: {
                    Text("Choose your movie library folder or a single movie folder. Nothing is renamed until you press Rename.")
                } actions: {
                    Button("Choose Folder…") { model.chooseFolder(settings: settings) }
                }
            }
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
        let chosen = model.movies.filter { ids.contains($0.id) }
        Menu("Source") {
            ForEach(Self.sources, id: \.self) { source in
                Toggle(source.replacingOccurrences(of: ".", with: " "), isOn: Binding(
                    get: { !chosen.isEmpty && chosen.allSatisfy { $0.effectiveSource == source } },
                    set: { _ in model.setSource(source, for: ids, settings: settings) }))
            }
            Button("Custom…") { askForSource(ids, current: chosen.first?.effectiveSource) }
            Divider()
            Toggle("REMUX", isOn: Binding(
                get: { !chosen.isEmpty && chosen.allSatisfy(\.effectiveRemux) },
                set: { model.setRemux($0, for: ids, settings: settings) }))
            Divider()
            Button("Automatic (from Old Name)") { model.setSource(nil, for: ids, settings: settings) }
        }
        .disabled(chosen.isEmpty)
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
        Divider()
        let allSkipped = !ids.isEmpty && model.movies.filter { ids.contains($0.id) }.allSatisfy(\.skipped)
        Button(allSkipped ? "Don't Skip" : "Skip") { model.setSkipped(!allSkipped, for: ids, settings: settings) }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(ids)) }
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
                Text(model.progress.total > 0 ? "Reading \(model.progress.done) of \(model.progress.total) movies…" : "Working…")
                    .foregroundStyle(.secondary)
            } else if !model.movies.isEmpty {
                let counts = Dictionary(grouping: model.movies, by: \.status).mapValues(\.count)
                Text("\(model.movies.count) movies · \(counts[.rename] ?? 0) rename · \(counts[.check] ?? 0) check · "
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
        if model.movies.isEmpty { return "Choose a folder first" }
        if model.operations.isEmpty { return "Nothing to rename: check at least one movie" }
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
            .help("Choose the library folder or a single movie folder")

            Button {
                if model.isWorking { model.stop() } else { model.rescan(settings: settings) }
            } label: {
                ActionIcon(title: model.isWorking ? "Stop" : "Rescan", icon: model.isWorking ? "stop.fill" : "arrow.clockwise")
            }
            .disabled(model.root == nil)
            .keyboardShortcut(model.isWorking ? KeyboardShortcut(".", modifiers: .command) : nil)
            .help(model.isWorking ? "Stop reading (⌘.)" : "Read the folder and look up the movies again")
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
            .disabled(model.movies.isEmpty)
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
            .help(renameDisabledReason ?? "Rename the checked movies")
        }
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
