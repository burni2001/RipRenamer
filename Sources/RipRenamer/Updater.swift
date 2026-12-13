import AppKit
import Foundation
import RipRenamerCore

/// Looks for a newer GitHub release and, on request, replaces the running app with it.
@MainActor
enum Updater {
    static var currentVersion: AppVersion {
        AppVersion(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") ?? AppVersion("0")!
    }
    static var currentVersionText: String { currentVersion.description }

    private static var isChecking = false

    /// Automatic check on start: at most once a day, silent unless there is an update.
    static func checkAtLaunch(settings: AppSettings) async {
        guard settings.autoCheckUpdates else { return }
        if let last = settings.lastUpdateCheck, Date().timeIntervalSince(last) < 24 * 3600 { return }
        await check(settings: settings, manual: false)
    }

    static func check(settings: AppSettings, manual: Bool) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let release = try await UpdateChecker.fetchLatest()
            settings.lastUpdateCheck = Date()
            guard let update = UpdateChecker.newer(than: currentVersion, release: release) else {
                if manual { info("You're up to date", "RipRenamer \(currentVersion) is the latest version.") }
                return
            }
            if confirm(update) { await install(update) }
        } catch {
            guard manual else { return }
            if case UpdateChecker.Failure.noRelease = error {
                info("No update available", "There is no release yet.")
            } else {
                info("Couldn't check for updates", error.localizedDescription)
            }
        }
    }

    private static func info(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private static func confirm(_ release: ReleaseInfo) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Version \(release.version) is available"
        let notes = release.notes.isEmpty ? "No release notes." : release.notes
        alert.informativeText = "You have \(currentVersion)."
        // A fixed-size notes area that scrolls, so the dialog is the same size for every release.
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 300))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        text.isEditable = false
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        text.string = notes
        text.textContainerInset = NSSize(width: 6, height: 6)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Install and Relaunch")
        alert.addButton(withTitle: "Later")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func install(_ release: ReleaseInfo) async {
        let target = Bundle.main.bundleURL
        guard target.pathExtension == "app" else {
            info("Can't update this copy", "RipRenamer isn't running from an app bundle. Install the release manually.")
            return
        }
        do {
            let newApp = try await download(release)
            try launchReplacer(newApp: newApp, target: target)
            NSApplication.shared.terminate(nil)
        } catch {
            info("Update failed", error.localizedDescription)
        }
    }

    private struct UpdateError: LocalizedError {
        let errorDescription: String?
    }

    /// Downloads and unpacks the zip; returns the new .app in a temporary folder.
    private static func download(_ release: ReleaseInfo) async throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("RipRenamer-update-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let (file, response) = try await URLSession.shared.download(from: release.downloadURL)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UpdateError(errorDescription: "Download failed (HTTP \(http.statusCode)).")
        }
        let zip = dir.appendingPathComponent("RipRenamer.zip")
        try fm.moveItem(at: file, to: zip)
        let out = dir.appendingPathComponent("unpacked")
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path])
        guard let app = try fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) else {
            throw UpdateError(errorDescription: "The download contains no app.")
        }
        try run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        return app
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw UpdateError(errorDescription: "\((tool as NSString).lastPathComponent) failed (exit \(p.terminationStatus)).")
        }
    }

    /// Starts a detached shell script that waits for this process to end, swaps the app and reopens it.
    private static func launchReplacer(newApp: URL, target: URL) throws {
        let script = """
        #!/bin/zsh
        while kill -0 "$1" 2>/dev/null; do sleep 0.3; done
        rm -rf "$3"
        /usr/bin/ditto "$2" "$3" && /usr/bin/open "$3"
        rm -rf "$(dirname "$(dirname "$2")")"
        """
        let scriptURL = newApp.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("replace.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        p.arguments = ["/bin/zsh", scriptURL.path, String(ProcessInfo.processInfo.processIdentifier), newApp.path, target.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
    }
}
