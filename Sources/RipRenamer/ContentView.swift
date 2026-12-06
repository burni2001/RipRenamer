import SwiftUI
import AppKit
import RipRenamerCore

struct ContentView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScanModel.self) private var model
    @State private var selection: ScanItem.ID?
    @State private var showInspector = true

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                Banner(text: message)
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
    }

    private var table: some View {
        Table(model.items, selection: $selection) {
            TableColumn("File") { item in
                Text(item.url.lastPathComponent).help(item.url.path)
            }
            .width(min: 180, ideal: 240)
            TableColumn("Disc Label") { item in Text(Format.label(item.label)) }
                .width(min: 140, ideal: 200)
            TableColumn("Length") { item in
                Text(item.info.map { Format.duration($0.duration) } ?? "–").monospacedDigit()
            }
            .width(60)
            TableColumn("Video") { item in
                Text(item.quality.map { [$0.resolution, $0.video].compactMap { $0 }.joined(separator: " ") } ?? "–")
            }
            .width(min: 100, ideal: 140)
            TableColumn("Audio") { item in Text(item.quality?.audio ?? "–") }
                .width(min: 90, ideal: 130)
            TableColumn("Language") { item in Text(item.quality?.language ?? "English/other") }
                .width(min: 70, ideal: 90)
            TableColumn("Chapters") { item in
                Text(item.info.map { "\($0.chapters.count)" } ?? "–").monospacedDigit()
            }
            .width(60)
            TableColumn("Type") { item in TypeBadge(item: item) }
                .width(min: 90, ideal: 110)
            TableColumn("Notes") { item in
                Text(item.error ?? item.classification?.reasons.joined(separator: "; ") ?? "")
                    .foregroundStyle(item.error == nil ? Color.secondary : Color.red)
                    .help(item.error ?? item.classification?.reasons.joined(separator: "\n") ?? "")
            }
            .width(min: 160, ideal: 320)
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

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await model.scan(settings: settings) }
            } label: {
                Label("Scan", systemImage: "arrow.clockwise")
            }
            .disabled(model.isScanning)
            .help("Scan the inbox folder (⌘R)")
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                chooseFolder()
            } label: {
                Label("Choose Folder", systemImage: "folder")
            }
            .help("Scan a different folder")
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                showInspector.toggle()
            } label: {
                Label("Details", systemImage: "sidebar.right")
            }
        }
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

private struct Banner: View {
    let text: String

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(text).textSelection(.enabled)
            Spacer()
        }
        .padding(8)
        .background(.yellow.opacity(0.12))
    }
}

private struct StatusBar: View {
    @Environment(ScanModel.self) private var model

    var body: some View {
        HStack {
            if model.isScanning {
                ProgressView(value: Double(model.progress.done),
                             total: Double(max(model.progress.total, 1)))
                    .frame(width: 160)
                Text("Reading \(model.progress.done) of \(model.progress.total)…")
            } else {
                Text(summary)
            }
            Spacer()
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
        return "\(items.count) files · \(review) need review"
    }
}

struct TypeBadge: View {
    let item: ScanItem

    var body: some View {
        if let classification = item.classification {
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
