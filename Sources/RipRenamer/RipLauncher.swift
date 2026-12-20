import SwiftUI
import AppKit

/// Starts the MakeMKV auto-rip script: as a launchd job with its output in the main window (default),
/// or in Terminal (setting "Run in Terminal").
///
/// In Terminal mode the script runs there on purpose: macOS asks for access to removable media for every title when
/// MakeMKV (ad-hoc signed) reads a disc itself. Started from Terminal, which is signed by Apple, the
/// permission of Terminal applies and stays. Terminal needs Full Disk Access once.
@MainActor
enum RipLauncher {
    static let defaultMakeMKVCon = "/Applications/MakeMKV.app/Contents/MacOS/makemkvcon"

    static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RipRenamer", isDirectory: true)
    }

    /// The script inside the app bundle.
    private static var bundledScript: URL? {
        Bundle.main.url(forResource: "autorip", withExtension: "sh")
    }

    /// The makemkvcon binary: the override path if it is executable, else the usual install locations.
    static func locate(override: String = "") -> URL? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let candidates = (override.isEmpty ? [] : [override]) + [
            defaultMakeMKVCon,
            home + "/Applications/MakeMKV.app/Contents/MacOS/makemkvcon",
            "/opt/homebrew/bin/makemkvcon",
            "/usr/local/bin/makemkvcon",
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    static func start(inbox: String) {
        let defaults = UserDefaults.standard
        let configured = defaults.string(forKey: "makemkvconPath") ?? ""
        let makemkvcon = locate(override: configured)?.path ?? (configured.isEmpty ? defaultMakeMKVCon : configured)
        let minLength = max(0, defaults.object(forKey: "ripMinLength") as? Int ?? 600)

        guard FileManager.default.isExecutableFile(atPath: makemkvcon) else {
            alert("MakeMKV not found", "makemkvcon was not found at\n\(makemkvcon)\n\nInstall MakeMKV or set the path in Settings → Ripping.")
            return
        }
        guard !inbox.isEmpty else {
            alert("No inbox folder", "Choose the MakeMKV rips folder in Settings → Folders first.")
            return
        }
        guard let bundled = bundledScript else {
            alert("Script missing", "autorip.sh is not part of this build. Build the app with build.sh.")
            return
        }
        do {
            try FileManager.default.createDirectory(at: supportFolder, withIntermediateDirectories: true)
            let script = supportFolder.appendingPathComponent("autorip.sh")
            try? FileManager.default.removeItem(at: script)
            try FileManager.default.copyItem(at: bundled, to: script)

            // Rips on an external disk: the script checks that the disk is mounted.
            let volume = volumeRoot(of: inbox)
            if !defaults.bool(forKey: "ripInTerminal") {
                try startJob(script: script, makemkvcon: makemkvcon, inbox: inbox, volume: volume, minLength: minLength)
                return
            }
            let launcher = supportFolder.appendingPathComponent("Rip Discs.command")
            let text = """
            #!/bin/bash
            export MAKEMKVCON=\(quote(makemkvcon))
            export OUTDIR=\(quote(inbox))
            export VOLUME=\(quote(volume))
            exec /bin/bash \(quote(script.path)) \(minLength)
            """
            try text.write(to: launcher, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)

            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                alert("Terminal not found", "Open Terminal and run:\n\(launcher.path)")
                return
            }
            NSWorkspace.shared.open([launcher], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            alert("Could not start ripping", error.localizedDescription)
        }
    }

    static let jobLabel = "com.riprenamer.rip"

    /// Runs the script as a launchd agent. launchd, not RipRenamer, is then the responsible process, so macOS does
    /// not ask about removable media for every title, and the rip goes on if the app quits. The output goes to
    /// rip.log, which the panel in the main window follows.
    private static func startJob(script: URL, makemkvcon: String, inbox: String, volume: String, minLength: Int) throws {
        let log = RipLog.logURL
        try Data().write(to: log)
        RipLog.shared.reset()
        let plist: [String: Any] = [
            "Label": jobLabel,
            "ProgramArguments": ["/bin/bash", script.path, String(minLength)],
            "EnvironmentVariables": [
                "MAKEMKVCON": makemkvcon, "OUTDIR": inbox, "VOLUME": volume, "PANEL": "1",
                "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            ],
            "StandardOutPath": log.path,
            "StandardErrorPath": log.path,
            "RunAtLoad": true,
        ]
        let file = supportFolder.appendingPathComponent("\(jobLabel).plist")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: file)
        let domain = "gui/\(getuid())"
        _ = launchctl(["bootout", "\(domain)/\(jobLabel)"])
        let result = launchctl(["bootstrap", domain, file.path])
        guard result.status == 0 else {
            alert("Could not start ripping", "launchctl failed (\(result.status)): \(result.output)")
            return
        }
        UserDefaults.standard.set(true, forKey: "ripPanelVisible")
    }

    /// Removes the finished job from launchd.
    static func removeJob() {
        _ = launchctl(["bootout", "gui/\(getuid())/\(jobLabel)"])
    }

    private static func launchctl(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// "/Volumes/Name" for a folder on an external volume, otherwise empty (no mount check).
    static func volumeRoot(of path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return "" }
        return "/Volumes/\(parts[1])"
    }

    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

/// Settings tab "Ripping".
struct RipSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @AppStorage("makemkvconPath") private var makemkvconPath = ""
    @AppStorage("ripMinLength") private var minLength = 600
    @AppStorage("ripInTerminal") private var inTerminal = false

    var body: some View {
        Form {
            Section {
                TextField("makemkvcon path", text: $makemkvconPath, prompt: Text("Automatic"))
                LabeledContent("Found", value: RipLauncher.locate(override: makemkvconPath)?.path
                               ?? "Not found – install MakeMKV from makemkv.com")
                Stepper(value: $minLength, in: 0...7200, step: 60) {
                    LabeledContent("Skip titles shorter than", value: "\(minLength / 60) min")
                }
                Toggle("Run in Terminal", isOn: $inTerminal)
                LabeledContent("Rips go to", value: settings.inboxFolder.isEmpty ? "Not set (Folders tab)" : settings.inboxFolder)
            } header: {
                Text("Ripping")
            } footer: {
                Text("Choose File → Start MakeMKV… (⇧⌘R). The output shows in a panel at the bottom of the main window (View → Show MakeMKV Panel, ⇧⌘M); the rip keeps running if you quit RipRenamer. With Run in Terminal the script runs in Terminal instead, because macOS can ask for access to removable media for every title when MakeMKV is started by an app: give Terminal Full Disk Access once (System Settings → Privacy & Security). Close the MakeMKV app while ripping. Each finished disc is ejected; Stop (or Ctrl+C in Terminal) ends it. If the panel says macOS blocks writing to the rips folder, add /bin/bash to System Settings → Privacy & Security → Full Disk Access (in the file picker press ⇧⌘G and type /bin/bash), or use Run in Terminal.")
            }
        }
        .formStyle(.grouped)
    }
}
