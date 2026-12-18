import SwiftUI
import Observation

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

    private var offset: UInt64 = 0
    private var partial = ""
    private var nextID = 0
    private static let maxLines = 2000

    static var logURL: URL { RipLauncher.supportFolder.appendingPathComponent("rip.log") }

    /// A new rip starts: the panel begins empty.
    func reset() {
        lines = []; disc = ""; percent = nil; elapsed = 0; remaining = -1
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
        } else if line.hasPrefix("@PROGRESS ") {
            let parts = line.dropFirst(10).split(separator: " ").compactMap { Int($0) }
            if parts.count == 3 { percent = parts[0]; elapsed = parts[1]; remaining = parts[2] }
        } else if !line.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.append(Line(id: nextID, text: line))
            nextID += 1
        }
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
            Button { visible = false } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("Hide the MakeMKV panel (⇧⌘M)")
        }
        .font(.callout)
    }

    private func timing(_ percent: Int) -> String {
        var text = "\(percent) %  ·  \(RipLog.clock(log.elapsed))"
        if log.remaining >= 0 { text += "  ·  ~\(RipLog.clock(log.remaining)) left" }
        return text
    }

    private var output: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(log.lines) { line in
                        Text(line.text).id(line.id)
                    }
                }
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: log.lines.last?.id) { _, last in
                if let last { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onAppear { if let last = log.lines.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
        }
        .padding(6)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }
}
