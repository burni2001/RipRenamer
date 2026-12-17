import SwiftUI
import AppKit
import RipRenamerCore

struct ContentView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScanModel.self) private var model
    @State private var deleteKeyMonitor: Any?
    @State private var showInspector = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    /// Column order, visibility and widths as JSON, readable with `defaults read`.
    @AppStorage("tableColumnLayout") private var columnLayoutJSON = ""
    @AppStorage("tableSort") private var sortJSON = ""
    @State private var sortOrder = [ColumnComparator(column: .file)]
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
                .overlay(alignment: .trailing) {
                if showInspector {
                    DetailView(item: model.selection.count == 1 ? model.items.first { model.selection.contains($0.id) } : nil)
                        .scrollContentBackground(.hidden)
                        .containerShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .frame(width: 340)
                        .frame(maxHeight: .infinity)
                        .modifier(GlassPanel())
                        .padding(.top, 40)
                        .padding([.trailing, .bottom], 12)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            StatusBar()
        }
        .toolbar(id: "main") { toolbar }
        .dropDestination(for: URL.self) { urls, _ in
            guard let folder = urls.first(where: \.hasDirectoryPath) ?? urls.first?.deletingLastPathComponent()
            else { return false }
            model.startScan(settings: settings, folder: folder.path)
            return true
        }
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

    /// The rows in display order. model.items, selection and checkmarks stay untouched.
    private var sortedItems: [ScanItem] {
        let sort = sortOrder.first.map { TableSort(column: $0.column, ascending: $0.order == .forward) } ?? .standard
        return TableSorting.sorted(model.items, ascending: sort.ascending,
                                   key: { model.sortKey(for: $0, column: sort.column) },
                                   fileName: { $0.url.lastPathComponent })
    }

    private var table: some View {
        Table(sortedItems, selection: Bindable(model).selection, sortOrder: $sortOrder, columnCustomization: $columnCustomization) {
            // Default order, widths and visibility follow Bernhard's layout of 2026-12-08.
            Group {
            TableColumn("Type", sortUsing: ColumnComparator(column: .type)) { (item: ScanItem) in TypeBadge(model: model, item: item) }
                .width(min: 70, ideal: 82)
                .customizationID("type")
            TableColumn("File", sortUsing: ColumnComparator(column: .file)) { (item: ScanItem) in
                Text(item.url.lastPathComponent).help(item.url.path)
            }
            .width(min: 180, ideal: 235)
            .customizationID("file")
            .disabledCustomizationBehavior(.visibility)
            TableColumn("Length", sortUsing: ColumnComparator(column: .length)) { (item: ScanItem) in
                Text(item.info.map { Format.duration($0.duration) } ?? "–").monospacedDigit()
            }
            .width(60)
            .customizationID("length")
            TableColumn("New Name", sortUsing: ColumnComparator(column: .newName)) { (item: ScanItem) in NewNameCell(model: model, item: item) }
                .width(min: 200, ideal: 344)
                .customizationID("newname")
            .disabledCustomizationBehavior(.visibility)
            TableColumn("Confidence", sortUsing: ColumnComparator(column: .confidence)) { (item: ScanItem) in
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
            TableColumn("Video", sortUsing: ColumnComparator(column: .video)) { (item: ScanItem) in
                Text(item.quality.map { [$0.resolution, $0.video].compactMap { $0 }.joined(separator: " ") } ?? "–")
            }
            .width(min: 80, ideal: 92)
            .customizationID("video")
            TableColumn("Audio", sortUsing: ColumnComparator(column: .audio)) { (item: ScanItem) in Text(item.quality?.audio ?? "–") }
                .width(min: 80, ideal: 92)
                .customizationID("audio")
            TableColumn("Language", sortUsing: ColumnComparator(column: .language)) { (item: ScanItem) in Text(item.quality?.language ?? "English/other") }
                .width(min: 70, ideal: 86)
                .customizationID("language")
            TableColumn("Notes", sortUsing: ColumnComparator(column: .notes)) { (item: ScanItem) in
                Text(item.error ?? item.classification?.reasons.joined(separator: "; ") ?? "")
                    .foregroundStyle(item.error == nil ? Color.secondary : Color.red)
                    .help(item.error ?? item.classification?.reasons.joined(separator: "\n") ?? "")
            }
            .width(min: 120, ideal: 220)
            .customizationID("notes")
            TableColumn("Destination", sortUsing: ColumnComparator(column: .destination)) { (item: ScanItem) in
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
            TableColumn("Disc Label", sortUsing: ColumnComparator(column: .label)) { (item: ScanItem) in Text(Format.label(item.label)) }
                .width(min: 140, ideal: 200)
                .customizationID("label")
                .defaultVisibility(.hidden)
            TableColumn("Test") { (item: ScanItem) in BenchmarkCell(model: model, item: item) }
                .width(min: 60, ideal: 90)
                .customizationID("test")
                .defaultVisibility(.hidden)
            }
            // Empty last column: scrolling right brings every real column out from under the glass panel.
            TableColumn("") { (_: ScanItem) in Color.clear }
                .width(showInspector ? 340 + 24 : 0)
                .customizationID("inspector-spacer")
                .disabledCustomizationBehavior(.all)
        }
        .onAppear {
            model.settingsRef = settings
            model.checkInterruptedRuns()
            // After the dialog about an interrupted run, if there was one.
            model.scanAtLaunch(settings: settings)
            if let data = sortJSON.data(using: .utf8), let saved = try? JSONDecoder().decode(TableSort.self, from: data) {
                sortOrder = [ColumnComparator(column: saved.column, order: saved.ascending ? .forward : .reverse)]
            }
            if let data = columnLayoutJSON.data(using: .utf8),
               let saved = try? JSONDecoder().decode(TableColumnCustomization<ScanItem>.self, from: data) {
                columnCustomization = saved
            }
        }
        .onChange(of: sortOrder) {
            guard let first = sortOrder.first,
                  let data = try? JSONEncoder().encode(TableSort(column: first.column, ascending: first.order == .forward))
            else { return }
            sortJSON = String(decoding: data, as: UTF8.self)
        }
        .onChange(of: columnCustomization) {
            if let data = try? JSONEncoder().encode(columnCustomization) {
                columnLayoutJSON = String(decoding: data, as: UTF8.self)
            }
        }
        .contextMenu(forSelectionType: ScanItem.ID.self) { urls in
            Button("Play") { for url in urls { NSWorkspace.shared.open(url) } }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
            Divider()
            Button("Treat as Movie") { model.setKind(.movie, for: urls) }
            Button("Treat as Episode") { model.setKind(.episode, for: urls) }
            Button("Ignore") { model.setKind(.extra, for: urls) }
            Divider()
            Button("Copy Report of Selected Files") { model.copyReport(of: urls, settings: settings) }
            Divider()
            Button("Automatic Type") { model.setKind(nil, for: urls) }
            Divider()
            Button("Move to Trash") { model.moveToTrash(urls) }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(!model.canTrash)
        } primaryAction: { urls in
            // Double-click: play, like the menu item.
            for url in urls { NSWorkspace.shared.open(url) }
        }
        // Backspace or Command-Backspace moves the selected files to the Trash, like in Finder.
        // A local monitor, because the table's NSTableView eats the key before SwiftUI's onKeyPress sees it.
        .onAppear {
            guard deleteKeyMonitor == nil else { return }
            deleteKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
                guard event.keyCode == 51 || event.keyCode == 117, // Backspace, forward Delete
                      mods.isEmpty || mods == .command,
                      event.window?.firstResponder is NSTableView,
                      !model.selection.isEmpty, model.canTrash
                else { return event }
                model.moveToTrash(model.selection)
                return nil
            }
        }
        .onDisappear {
            if let monitor = deleteKeyMonitor { NSEvent.removeMonitor(monitor) }
            deleteKeyMonitor = nil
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

    /// Files were loaded and not matched yet: Match is the next step, so it is the one highlighted.
    private var matchIsNext: Bool {
        model.matchPending && model.hasMatchableItems && !model.isMatching && !model.isScanning
    }

    private var applyDisabledReason: String? {
        if model.isScanning { return "Wait until the scan is finished" }
        if model.isApplying { return "Wait until the current run is finished" }
        if model.items.isEmpty { return "Scan a folder first" }
        if model.plannedOperations.isEmpty { return "Nothing to rename: match files and check at least one" }
        return nil
    }

    @ToolbarContentBuilder
    private var toolbar: some CustomizableToolbarContent {
        // Keep the item list and order stable: macOS resets the user's customization when the default items change.
        // Two halves: a toolbar builder takes at most 10 items.
        leadingToolbarItems
        trailingToolbarItems
    }

    @ToolbarContentBuilder
    private var leadingToolbarItems: some CustomizableToolbarContent {
        ToolbarItem(id: "folder") {
            Button {
                chooseFolder()
            } label: {
                ActionIcon(title: "Folder", icon: "folder")
            }
            .help("Scan a different folder")
        }
        ToolbarItem(id: "scan") {
            let stopScan = model.isScanning && model.canStop
            Button {
                if stopScan { model.stop() } else { model.startScan(settings: settings) }
            } label: {
                ActionIcon(title: stopScan ? "Stop" : "Scan", icon: stopScan ? "stop.fill" : "arrow.clockwise")
            }
            .disabled(model.isScanning && !model.canStop)
            .keyboardShortcut(stopScan ? KeyboardShortcut(".", modifiers: .command) : nil)
            .help(stopScan ? "Stop the scan (⌘.)" : model.isScanning ? "A scan is running" : "Scan the inbox folder (⌘R)")
        }
        groupSpacer("spacer.scan")
        ToolbarItem(id: "match") {
            let stopMatch = model.isMatching && model.canStop
            Button {
                if stopMatch { model.stop() } else {
                    // Option-click: look at every file again, not only the new ones.
                    model.startMatch(settings: settings, rematchAll: NSEvent.modifierFlags.contains(.option))
                }
            } label: {
                ActionIcon(title: stopMatch ? "Stop" : "Match", icon: stopMatch ? "stop.fill" : "wand.and.stars")
            }
            .disabled(stopMatch ? false : model.isMatching || model.isScanning || !model.hasMatchableItems)
            .keyboardShortcut(stopMatch ? KeyboardShortcut(".", modifiers: .command) : nil)
            .modifier(ProminentGlass(active: matchIsNext))
            .help(stopMatch ? "Stop matching (⌘.)" : model.isMatching ? "Matching is running"
                  : model.hasMatchableItems
                  ? "Look up movies on TMDB and episodes on TheTVDB. Files matched before are kept (Option-click: match all again)"
                  : "Scan a folder with movies or episodes first. Right-click a file to set its type.")
        }
        ToolbarItem(id: "mode") {
            Menu {
                Picker("Apply mode", selection: Bindable(settings).moveToLibrary) {
                    Text("Rename only").tag(false)
                    Text("Rename and move to library").tag(true)
                }
                .pickerStyle(.inline)
            } label: {
                ActionIcon(title: "Mode", icon: "slider.horizontal.3")
            }
            .help("What Apply does: rename only, or rename and move into the library")
        }
        groupSpacer("spacer.match")
        ToolbarItem(id: "undo") {
            Button {
                Task { await model.undoLast(settings: settings) }
            } label: {
                ActionIcon(title: "Undo", icon: "arrow.uturn.backward")
            }
            .disabled(!model.canUndo || model.isScanning || model.isApplying)
            .help(model.canUndo ? "Undo the last rename run" : "Nothing to undo")
        }
        ToolbarItem(id: "report") {
            Menu {
                Button("Copy Report of Unrecognized Files") { model.copyReport(scope: .needsAttention, settings: settings) }
                Button("Copy Report of All Files") { model.copyReport(scope: .everything, settings: settings) }
            } label: {
                ActionIcon(title: "Report", icon: "doc.on.clipboard")
            } primaryAction: {
                model.copyReport(scope: .needsAttention, settings: settings)
            }
            .disabled(model.items.isEmpty)
            .help(model.items.isEmpty ? "Scan a folder first"
                  : "Copy a text report of the files that weren't recognized, to paste into the chat")
        }
    }

    @ToolbarContentBuilder
    private var trailingToolbarItems: some CustomizableToolbarContent {
        groupSpacer("spacer.undo")
        ToolbarItem(id: "apply") {
            Button {
                confirmApply = true
            } label: {
                ActionIcon(title: settings.moveToLibrary ? "Move" : "Rename", icon: "checkmark.circle.fill")
            }
            .disabled(applyDisabledReason != nil)
            .modifier(ProminentGlass(active: applyDisabledReason == nil && !matchIsNext))
            .help(applyDisabledReason ?? (settings.moveToLibrary
                  ? "Rename the checked files and move them into the library"
                  : "Rename the checked files"))
        }
        groupSpacer("spacer.apply")
        ToolbarItem(id: "library") {
            Button {
                if LibraryModel.shared.chooseFolder(settings: settings) { openWindow(id: LibraryWindow.id) }
            } label: {
                ActionIcon(title: "Library", icon: "books.vertical")
            }
            .disabled(LibraryModel.shared.isWorking)
            .help("Rename movies and series in your library (⇧⌘L)")
        }
        ToolbarItem(id: "rip") {
            RipToolbarItem()
        }
        ToolbarItem(id: "details") {
            Button {
                withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .default) { showInspector.toggle() }
            } label: {
                ActionIcon(title: "Details", icon: "sidebar.right")
            }
            .help("Show or hide the details panel")
        }
        // Palette only: wider gaps than the standard space. Toolbar items are at least 36 pt wide.
        extraSpace("space.wide", title: "Wide Space", width: 36)
        extraSpace("space.extraWide", title: "Extra Wide Space", width: 72)
    }

    /// Empty, fixed-width toolbar item that is hidden by default and offered in Customize Toolbar.
    @ToolbarContentBuilder
    private func extraSpace(_ id: String, title: String, width: CGFloat) -> some CustomizableToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(id: id, showsByDefault: false) { ToolbarGap(title: title, width: width) }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(id: id, showsByDefault: false) { ToolbarGap(title: title, width: width) }
        }
    }

    /// Gap between the default button groups (macOS 26+; older systems show the buttons in one row).
    @ToolbarContentBuilder
    private func groupSpacer(_ id: String) -> some CustomizableToolbarContent {
        if #available(macOS 26, *) { ToolbarSpacer(.fixed) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: settings.inboxFolder)
        if panel.runModal() == .OK, let url = panel.url {
            model.startScan(settings: settings, folder: url.path)
        }
    }
}

/// Empty, fixed-width toolbar gap; the title names it in the Customize Toolbar palette.
/// The palette shows a rendered copy of the item, in which no AppKit view exists, so the
/// placeholder box is drawn until the view is placed in a real window.
struct ToolbarGap: View {
    let title: String
    let width: CGFloat
    @State private var inWindow = false

    var body: some View {
        Label {
            Text(title)
        } icon: {
            ZStack {
                if !inWindow {
                    Rectangle().strokeBorder(Color.secondary, lineWidth: 1)
                }
                WindowProbe { inWindow = $0 }
            }
            .frame(width: width, height: 28)
        }
        .labelStyle(.iconOnly)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Reports whether its view is in a window.
private struct WindowProbe: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ProbeView { ProbeView(onChange: onChange) }
    func updateNSView(_ view: ProbeView, context: Context) { view.onChange = onChange }

    final class ProbeView: NSView {
        var onChange: (Bool) -> Void

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let inWindow = window != nil
            DispatchQueue.main.async { [weak self] in self?.onChange(inWindow) }
        }
    }
}

/// Icon-only toolbar label; the title shows as the tooltip text and for VoiceOver.
struct ActionIcon: View {
    let title: String
    let icon: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Label(title, systemImage: icon).labelStyle(.iconOnly)
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
    }
}

/// Main toolbar action: tinted prominent Liquid Glass (prominent bordered before macOS 26).
struct ProminentGlass: ViewModifier {
    let active: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if !active {
            content
        } else if #available(macOS 26, *) {
            content.buttonStyle(.glassProminent).tint(.green)
        } else {
            content.buttonStyle(.borderedProminent).tint(.green)
        }
    }
}

/// Floating Liquid Glass panel (material before macOS 26).
private struct GlassPanel: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

private struct PendingChoice: Identifiable {
    let id: String
}

struct Banner: View {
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
    @State private var confirmCancel = false

    /// "Copying 3 of 12 · 42 % · 1.2 GB of 2.9 GB · 85 MB/s · about 4 min left"
    private func transferText(_ copy: TransferProgress) -> String {
        let bytes = ByteCountFormatter()
        let step = copy.phase == .verifying ? "Verifying" : "Copying"
        var parts = ["\(step) \(copy.fileIndex) of \(copy.fileCount)",
                     "\(Int((copy.fraction * 100).rounded())) %",
                     // Work counts every byte twice (copy, then verify); the text shows the data size.
                     "\(bytes.string(fromByteCount: copy.bytesDone / 2)) of \(bytes.string(fromByteCount: copy.bytesTotal / 2))"]
        if let speed = model.transferSpeed { parts.append("\(bytes.string(fromByteCount: Int64(speed)))/s") }
        parts.append(model.transferRemaining.map(ThroughputMeter.describe) ?? "estimating…")
        return parts.joined(separator: " · ")
    }
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack {
            if let copy = model.transferProgress {
                ProgressView(value: copy.fraction)
                    .frame(width: 160)
                Text(transferText(copy))
                    .lineLimit(1).truncationMode(.middle).monospacedDigit()
                Button("Cancel") { confirmCancel = true }
                    .buttonStyle(.link)
                    .confirmationDialog("Cancel this run?", isPresented: $confirmCancel) {
                        Button("Cancel Run", role: .destructive) { model.cancelTransfer() }
                        Button("Keep Going", role: .cancel) {}
                    } message: {
                        Text("The file being copied is removed. Files that are already done stay and Undo can bring them back.")
                    }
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
            let folder = model.lastScannedFolder ?? settings.inboxFolder
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)])
            } label: {
                Text(folder).lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .help("\(folder)\nClick to show in Finder")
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

/// Marks a table column as sortable. The rows are ordered by TableSorting, so compare is never called.
struct ColumnComparator: SortComparator, Hashable {
    var column: SortColumn
    var order: SortOrder = .forward

    func compare(_ lhs: ScanItem, _ rhs: ScanItem) -> ComparisonResult { .orderedSame }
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
                Text("Extra (likely)")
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
