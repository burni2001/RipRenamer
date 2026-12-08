import SwiftUI
import AppKit
import RipRenamerCore

struct ContentView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScanModel.self) private var model
    @State private var selection: ScanItem.ID?
    @State private var showInspector = true
    /// Column order, visibility and widths as JSON, readable with `defaults read`.
    @AppStorage("tableColumnLayout") private var columnLayoutJSON = ""
    @State private var columnCustomization = TableColumnCustomization<ScanItem>()
    @State private var confirmApply = false

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                Banner(text: message, style: .warning) { model.errorMessage = nil }
            }
            if let message = model.infoMessage {
                Banner(text: message, style: .info) { model.infoMessage = nil }
            }
            table
            StatusBar()
        }
        .inspector(isPresented: $showInspector) {
            DetailView(item: model.items.first { $0.id == selection })
                .inspectorColumnWidth(min: 260, ideal: 320, max: 480)
        }
        .toolbar { toolbar }
        .dropDestination(for: URL.self) { urls, _ in
            guard let folder = urls.first(where: \.hasDirectoryPath) ?? urls.first?.deletingLastPathComponent()
            else { return false }
            Task { await model.scan(settings: settings, folder: folder.path) }
            return true
        }
        .navigationSubtitle(model.lastScannedFolder ?? settings.inboxFolder)
        .confirmationDialog(applyTitle, isPresented: $confirmApply) {
            Button(settings.moveToLibrary ? "Move \(model.plannedOperations.count) Files to Library"
                                          : "Rename \(model.plannedOperations.count) Files") {
                Task { await model.apply(settings: settings) }
            }
            .disabled(!model.problems.isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(applyMessage)
        }
        .sheet(item: Binding(
            get: { model.pendingSeriesChoices.first.map(PendingChoice.init) },
            set: { _ in })) {
            SeriesChoiceSheet(groupKey: $0.id)
        }
    }

    private var applyTitle: String {
        model.problems.isEmpty
            ? (settings.moveToLibrary ? "Rename the checked files and move them into the library?" : "Rename the checked files?")
            : "Some renames can't be done"
    }

    private var applyMessage: String {
        let problems = model.problems
        if !problems.isEmpty {
            return problems.prefix(5).map(\.description).joined(separator: "\n")
        }
        let lines = model.plannedOperations.prefix(8).map {
            "\($0.source.lastPathComponent)\n→ \($0.destination.lastPathComponent)"
        }
        let more = model.plannedOperations.count > 8 ? "\n…" : ""
        return lines.joined(separator: "\n\n") + more + "\n\n" + model.applySummary()
    }

    private var table: some View {
        Table(model.items, selection: $selection, columnCustomization: $columnCustomization) {
            // Default order, widths and visibility follow Bernhard's layout of 2026-12-08.
            Group {
            TableColumn("Type") { (item: ScanItem) in TypeBadge(model: model, item: item) }
                .width(min: 70, ideal: 82)
                .customizationID("type")
            TableColumn("File") { (item: ScanItem) in
                Text(item.url.lastPathComponent).help(item.url.path)
            }
            .width(min: 180, ideal: 235)
            .customizationID("file")
            .disabledCustomizationBehavior(.visibility)
            TableColumn("Length") { (item: ScanItem) in
                Text(item.info.map { Format.duration($0.duration) } ?? "–").monospacedDigit()
            }
            .width(60)
            .customizationID("length")
            TableColumn("New Name") { (item: ScanItem) in NewNameCell(model: model, item: item) }
                .width(min: 200, ideal: 344)
                .customizationID("newname")
            .disabledCustomizationBehavior(.visibility)
            TableColumn("Confidence") { (item: ScanItem) in
                if let value = model.confidence(for: item) {
                    Text("\(Int((value * 100).rounded())) %").monospacedDigit()
                        .foregroundStyle(value >= Classifier.askThreshold ? Color.primary : Color.orange)
                } else {
                    Text("–").foregroundStyle(.secondary)
                }
            }
            .width(min: 50, ideal: 60)
            .customizationID("confidence")
            }
            Group {
            TableColumn("Video") { (item: ScanItem) in
                Text(item.quality.map { [$0.resolution, $0.video].compactMap { $0 }.joined(separator: " ") } ?? "–")
            }
            .width(min: 80, ideal: 92)
            .customizationID("video")
            TableColumn("Audio") { (item: ScanItem) in Text(item.quality?.audio ?? "–") }
                .width(min: 80, ideal: 92)
                .customizationID("audio")
            TableColumn("Language") { (item: ScanItem) in Text(item.quality?.language ?? "English/other") }
                .width(min: 70, ideal: 86)
                .customizationID("language")
            TableColumn("Notes") { (item: ScanItem) in
                Text(item.error ?? item.classification?.reasons.joined(separator: "; ") ?? "")
                    .foregroundStyle(item.error == nil ? Color.secondary : Color.red)
                    .help(item.error ?? item.classification?.reasons.joined(separator: "\n") ?? "")
            }
            .width(min: 120, ideal: 220)
            .customizationID("notes")
            TableColumn("Destination") { (item: ScanItem) in
                if let text = model.destinationText(for: item) {
                    Text(text)
                        .foregroundStyle(model.destinationIsProblem(for: item) ? Color.red : Color.secondary)
                        .help(model.placement(for: item)?.folder.path ?? text)
                } else {
                    Text("")
                }
            }
            .width(min: 140, ideal: 260)
            .customizationID("destination")
            TableColumn("Disc Label") { (item: ScanItem) in Text(Format.label(item.label)) }
                .width(min: 140, ideal: 200)
                .customizationID("label")
                .defaultVisibility(.hidden)
            TableColumn("Test") { (item: ScanItem) in BenchmarkCell(model: model, item: item) }
                .width(min: 60, ideal: 90)
                .customizationID("test")
                .defaultVisibility(.hidden)
            }
        }
        .onAppear {
            model.settingsRef = settings
            if let data = columnLayoutJSON.data(using: .utf8),
               let saved = try? JSONDecoder().decode(TableColumnCustomization<ScanItem>.self, from: data) {
                columnCustomization = saved
            }
        }
        .onChange(of: columnCustomization) {
            if let data = try? JSONEncoder().encode(columnCustomization) {
                columnLayoutJSON = String(decoding: data, as: UTF8.self)
            }
        }
        .contextMenu(forSelectionType: ScanItem.ID.self) { urls in
            Button("Copy Column Layout") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(columnLayoutJSON, forType: .string)
            }
            Divider()
            Button("Treat as Movie") { model.setKind(.movie, for: urls) }
            Button("Treat as Episode") { model.setKind(.episode, for: urls) }
            Button("Ignore") { model.setKind(.extra, for: urls) }
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
            Button("Play") { for url in urls { NSWorkspace.shared.open(url) } }
            Divider()
            Button("Copy Report of Selected Files") { model.copyReport(of: urls, settings: settings) }
            Divider()
            Button("Automatic Type") { model.setKind(nil, for: urls) }
        }
        .overlay {
            if model.items.isEmpty && !model.isScanning {
                ContentUnavailableView(
                    "No Rips Scanned",
                    systemImage: "opticaldisc",
                    description: Text("Press Scan to read \(settings.inboxFolder), or drop a folder here.")
                )
            }
        }
    }

    private var applyDisabledReason: String? {
        if model.isScanning { return "Wait until the scan is finished" }
        if model.isApplying { return "Wait until the current run is finished" }
        if model.items.isEmpty { return "Scan a folder first" }
        if model.plannedOperations.isEmpty { return "Nothing to rename: match files and check at least one" }
        return nil
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .principal) { toolbarTiles }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) { toolbarTiles }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                showInspector.toggle()
            } label: {
                Label("Details", systemImage: "sidebar.right")
            }
            .help("Show or hide the details panel")
        }
    }

    private var toolbarTiles: some View {
        HStack(spacing: 6) {
            Button {
                Task { await model.scan(settings: settings) }
            } label: {
                ActionLabel(title: "Scan", icon: "arrow.clockwise", tint: .accentColor)
            }
            .disabled(model.isScanning)
            .help(model.isScanning ? "A scan is running" : "Scan the inbox folder (⌘R)")

            Button {
                Task { await model.matchAll(settings: settings) }
            } label: {
                ActionLabel(title: "Match", icon: "wand.and.stars", tint: .purple)
            }
            .disabled(model.isMatching || model.isScanning || !model.hasMatchableItems)
            .help(model.isMatching ? "Matching is running"
                  : model.hasMatchableItems
                  ? "Look up movies on TMDB and episodes on TheTVDB"
                  : "Scan a folder with movies or episodes first. Right-click a file to set its type.")

            Button {
                confirmApply = true
            } label: {
                ActionLabel(title: settings.moveToLibrary ? "Move" : "Rename", icon: "checkmark.circle.fill", tint: .green)
            }
            .disabled(applyDisabledReason != nil)
            .help(applyDisabledReason ?? (settings.moveToLibrary
                  ? "Rename the checked files and move them into the library"
                  : "Rename the checked files"))

            Menu {
                Picker("Apply mode", selection: Bindable(settings).moveToLibrary) {
                    Text("Rename only").tag(false)
                    Text("Rename and move to library").tag(true)
                }
                .pickerStyle(.inline)
            } label: {
                ActionLabel(title: "Mode", icon: "slider.horizontal.3", tint: .accentColor)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(ToolbarTileStyle())
            .fixedSize()
            .help("What Apply does: rename only, or rename and move into the library")

            Button {
                Task { await model.undoLast(settings: settings) }
            } label: {
                ActionLabel(title: "Undo", icon: "arrow.uturn.backward", tint: .orange)
            }
            .disabled(!model.canUndo || model.isScanning || model.isApplying)
            .help(model.canUndo ? "Undo the last rename run" : "Nothing to undo")

            Menu {
                Button("Copy Report of Unrecognized Files") { model.copyReport(scope: .needsAttention, settings: settings) }
                Button("Copy Report of All Files") { model.copyReport(scope: .everything, settings: settings) }
            } label: {
                ActionLabel(title: "Report", icon: "doc.on.clipboard", tint: .accentColor)
            } primaryAction: {
                model.copyReport(scope: .needsAttention, settings: settings)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(ToolbarTileStyle())
            .fixedSize()
            .disabled(model.items.isEmpty)
            .help(model.items.isEmpty ? "Scan a folder first"
                  : "Copy a text report of the files that weren't recognized, to paste into the chat")

            Button {
                chooseFolder()
            } label: {
                ActionLabel(title: "Folder", icon: "folder", tint: .accentColor)
            }
            .help("Scan a different folder")
        }
        .buttonStyle(ToolbarTileStyle())
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: settings.inboxFolder)
        if panel.runModal() == .OK, let url = panel.url {
            Task { await model.scan(settings: settings, folder: url.path) }
        }
    }
}

/// Toolbar tile content: icon over title, same size and type for every action.
private struct ActionLabel: View {
    let title: String
    let icon: String
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).frame(height: 20)
            Text(title).font(.system(size: 11)).lineLimit(1)
        }
        .foregroundStyle(isEnabled ? tint : Color.secondary)
        .opacity(isEnabled ? 1 : 0.35)
        .frame(width: 64, height: 44)
    }
}

/// One shared rounded tile for every toolbar action: subtle fill, hover and pressed states, none when disabled.
private struct ToolbarTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration)
    }

    private struct Tile: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let fill: Double = !isEnabled ? 0.05 : configuration.isPressed ? 0.20 : hovering ? 0.13 : 0.07
            configuration.label
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(fill)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(isEnabled ? 0.12 : 0.06), lineWidth: 0.5))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onHover { hovering = $0 }
        }
    }
}

private struct PendingChoice: Identifiable {
    let id: String
}

private struct Banner: View {
    enum Style { case warning, info }

    let text: String
    let style: Style
    let dismiss: () -> Void

    var body: some View {
        HStack {
            Image(systemName: style == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(style == .warning ? Color.yellow : Color.blue)
            Text(text).textSelection(.enabled)
            Spacer()
            Button(action: dismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .padding(8)
        .background((style == .warning ? Color.yellow : Color.blue).opacity(0.12))
    }
}

private struct NewNameCell: View {
    let model: ScanModel
    let item: ScanItem

    var body: some View {
        if model.hasProposal(item) {
            if let name = model.newName(for: item) {
                HStack(spacing: 6) {
                    Toggle("", isOn: Binding(
                        get: { model.isIncluded(item) },
                        set: { model.setIncluded($0, for: item) }))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                    Text(name)
                        .foregroundStyle((model.confidence(for: item) ?? 0) >= Classifier.askThreshold
                                         ? Color.primary : Color.orange)
                        .help(name)
                }
            } else {
                Text(model.matchError(for: item) ?? "No match").foregroundStyle(.orange)
            }
        } else if model.isMatching, [MediaKind.movie, .episode].contains(model.kind(of: item)) {
            ProgressView().controlSize(.small)
        } else {
            Text("")
        }
    }
}

private struct StatusBar: View {
    @Environment(ScanModel.self) private var model

    var body: some View {
        HStack {
            if let copy = model.transferProgress {
                ProgressView(value: copy.fraction)
                    .frame(width: 160)
                let f = ByteCountFormatter()
                Text("Copying \(copy.file) – \(f.string(fromByteCount: copy.bytesDone)) of \(f.string(fromByteCount: copy.bytesTotal))")
                    .lineLimit(1).truncationMode(.middle)
            } else if model.isApplying {
                ProgressView().controlSize(.small)
                Text("Moving files…")
            } else if model.isMatching {
                ProgressView(value: Double(model.progress.done),
                             total: Double(max(model.progress.total, 1)))
                    .frame(width: 160)
                Text("Looking up \(model.progress.done) of \(model.progress.total)…")
            } else if model.isScanning {
                ProgressView(value: Double(model.progress.done),
                             total: Double(max(model.progress.total, 1)))
                    .frame(width: 160)
                Text("Reading \(model.progress.done) of \(model.progress.total)…")
            } else {
                Text(summary)
            }
            if let status = model.statusText {
                ProgressView().controlSize(.small)
                Text(status)
            }
            Spacer()
            TheTVDBAttribution()
                .font(.caption)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var summary: String {
        let items = model.items
        guard !items.isEmpty else { return "Ready" }
        let review = items.filter { $0.classification?.needsReview ?? true }.count
        let checked = model.plannedOperations.count
        if !model.hasMatchableItems {
            return "\(items.count) files · no movies or episodes found – right-click a file to set its type"
        }
        return "\(items.count) files · \(review) need review · \(checked) renames planned"
    }
}

struct TypeBadge: View {
    let model: ScanModel
    let item: ScanItem

    var body: some View {
        if let override = model.kindOverrides[item.url] {
            HStack(spacing: 4) {
                Image(systemName: "hand.point.up.left.fill").foregroundStyle(.blue)
                Text(override.rawValue)
            }
            .help("Set by you")
        } else if model.episodeProposals[item.url]?.likelyExtra == true {
            HStack(spacing: 4) {
                Image(systemName: "paperclip").foregroundStyle(.orange)
                Text("Maybe extra")
            }
            .help("Fits no episode of this season. Right-click → Ignore if it is a bonus feature.")
        } else if let classification = item.classification {
            HStack(spacing: 4) {
                Image(systemName: classification.needsReview ? "questionmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(classification.needsReview ? .orange : .green)
                Text(classification.kind.rawValue)
            }
            .help("Confidence \(Int(classification.confidence * 100)) %")
        } else {
            Text("–")
        }
    }
}


/// In test mode: did the content-based recognition find the episode from the (hidden) file name?
private struct BenchmarkCell: View {
    let model: ScanModel
    let item: ScanItem

    var body: some View {
        if let truth = model.benchmark?.truth[item.url] {
            let key = String(format: "S%02dE%02d", truth.season, truth.episode)
            switch model.verdict(for: item) {
            case .correct: Label(key, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .wrong: Label(key, systemImage: "xmark.circle.fill").foregroundStyle(.red)
            case .some(.none): Label(key, systemImage: "questionmark.circle").foregroundStyle(.orange)
            case nil: Text(key).foregroundStyle(.secondary)
            }
        } else {
            Text("")
        }
    }
}
