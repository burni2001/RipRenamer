import SwiftUI
import Observation
import AppKit

/// Follows the log file of the rip job and keeps what the panel shows: the current disc, the progress and the
/// text lines. The job (autorip.sh in panel mode) writes `@DISC name` and `@PROGRESS percent elapsed remaining`
/// lines between normal text lines.
@MainActor @Observable
final class RipLog {
    static let shared = RipLog()

    struct Line: Identifiable { let id: Int; let text: String }

    private(set) var lines: [Line] = []
    private(set) var disc = ""
    private(set) var percent: Int?
    private(set) var elapsed = 0
    private(set) var remaining = -1
    /// The script could not write to this folder (macOS blocks the background job): the panel shows a hint.
    private(set) var writeFailPath: String?

    private var offset: UInt64 = 0
    private var partial = ""
    private var nextID = 0
    private static let maxLines = 2000

    static var logURL: URL { RipLauncher.supportFolder.appendingPathComponent("rip.log") }

    /// A new rip starts: the panel begins empty.
    func reset() {
        lines = []; disc = ""; percent = nil; elapsed = 0; remaining = -1; writeFailPath = nil
        offset = 0; partial = ""
    }

    /// Reads new text from the log twice a second until the calling task is cancelled.
    func poll() async {
        while !Task.isCancelled {
            readNew()
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private func readNew() {
        guard let handle = try? FileHandle(forReadingFrom: Self.logURL) else { return }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < offset { reset() }
        guard size > offset else { return }
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.read(upToCount: Int(size - offset)), !data.isEmpty else { return }
        offset += UInt64(data.count)
        consume(String(decoding: data, as: UTF8.self))
    }

    func consume(_ chunk: String) {
        let text = partial + chunk.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var pieces = text.components(separatedBy: "\n")
        partial = pieces.removeLast()
        for piece in pieces { handle(piece) }
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
    }

    private func handle(_ line: String) {
        if line.hasPrefix("@DISC ") {
            disc = String(line.dropFirst(6))
            percent = nil; remaining = -1
        } else if line.hasPrefix("@WRITEFAIL ") {
            writeFailPath = String(line.dropFirst(11))
        } else if line.hasPrefix("@PROGRESS ") {
            let parts = line.dropFirst(10).split(separator: " ").compactMap { Int($0) }
            if parts.count == 3 { percent = parts[0]; elapsed = parts[1]; remaining = parts[2] }
        } else if !line.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.append(Line(id: nextID, text: line))
            nextID += 1
        }
    }

    /// The whole output as plain text, for the clipboard.
    func copyAll() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(lines.map(\.text).joined(separator: "\n"), forType: .string)
    }

    static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
    }
}

/// The MakeMKV area at the bottom of the main window: disc, progress bar and the script's output.
struct RipPanel: View {
    @State private var log = RipLog.shared
    @State private var monitor = RipMonitor.shared
    @AppStorage("ripPanelVisible") private var visible = false
    @AppStorage("ripPanelHeight") private var height = 200.0
    @State private var dragStart: Double?

    var body: some View {
        VStack(spacing: 0) {
            handle
            VStack(alignment: .leading, spacing: 6) {
                header
                if let path = log.writeFailPath { writeFailNotice(path) }
                output
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .frame(height: height)
        .background(.bar)
    }

    /// Drag to change the height.
    private var handle: some View {
        ZStack {
            Divider()
            Capsule().fill(.tertiary).frame(width: 36, height: 4)
        }
        .frame(height: 12)
        .contentShape(Rectangle())
        .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let start = dragStart ?? height
                dragStart = start
                height = min(600, max(100, start - value.translation.height))
            }
            .onEnded { _ in dragStart = nil })
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "opticaldisc")
            Text(log.disc.isEmpty ? (monitor.isRunning ? "Waiting for a disc…" : "MakeMKV is not running") : log.disc)
                .fontWeight(.medium).lineLimit(1)
            if let percent = log.percent {
                ProgressView(value: Double(percent), total: 100).frame(maxWidth: 260)
                Text(timing(percent)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("Copy Log") { log.copyAll() }
                .buttonStyle(.borderless).help("Copy the whole output")
            Button { visible = false } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("Hide the MakeMKV panel (⇧⌘M)")
        }
        .font(.callout)
    }

    private func writeFailNotice(_ path: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text("macOS blocks the background rip from writing to \(path). Give /bin/bash Full Disk Access, then start again. Or turn on “Run in Terminal” in Settings → Ripping.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Open Full Disk Access…") { Self.openFullDiskAccess() }
        }
        .padding(8)
        .background(Color.yellow.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
    }

    private static func openFullDiskAccess() {
        let urls = ["x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"]
        for text in urls { if let url = URL(string: text), NSWorkspace.shared.open(url) { return } }
    }

    private func timing(_ percent: Int) -> String {
        var text = "\(percent) %  ·  \(RipLog.clock(log.elapsed))"
        if log.remaining >= 0 { text += "  ·  ~\(RipLog.clock(log.remaining)) left" }
        return text
    }

    private var output: some View {
        LogTextView(lines: log.lines)
            .padding(2)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// The output as one text view, so any part of it can be selected and copied across lines. New lines are
/// appended (the selection stays), and the view follows the end unless you scrolled up.
private struct LogTextView: NSViewRepresentable {
    let lines: [RipLog.Line]

    final class Coordinator { var lastID = -1 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.drawsBackground = false
            text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            text.textColor = .labelColor
            text.isAutomaticQuoteSubstitutionEnabled = false
            text.textContainerInset = NSSize(width: 4, height: 4)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView, let storage = text.textStorage else { return }
        let coordinator = context.coordinator
        let attributes: [NSAttributedString.Key: Any] = [.font: text.font as Any, .foregroundColor: NSColor.labelColor]
        let fresh: [RipLog.Line]
        if lines.isEmpty {
            // A new rip: start with an empty view.
            storage.setAttributedString(NSAttributedString(string: "", attributes: attributes))
            coordinator.lastID = -1
            return
        }
        fresh = lines.filter { $0.id > coordinator.lastID }
        guard let last = fresh.last else { return }
        let visible = scroll.contentView.bounds
        let atEnd = visible.maxY >= (scroll.documentView?.frame.height ?? 0) - 24
        let appended = (storage.length > 0 ? "\n" : "") + fresh.map(\.text).joined(separator: "\n")
        storage.append(NSAttributedString(string: appended, attributes: attributes))
        coordinator.lastID = last.id
        if atEnd { text.scrollToEndOfDocument(nil) }
    }
}
