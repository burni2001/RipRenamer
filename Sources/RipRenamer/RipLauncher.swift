import SwiftUI
import AppKit

/// Starts the MakeMKV auto-rip script in Terminal, in the background, and shows its output in the panel.
///
/// The script runs in Terminal on purpose: macOS asks for access to removable media for every disc when
/// MakeMKV (ad-hoc signed) reads a disc on behalf of RipRenamer or of a launchd job. Started from Terminal, which is
/// signed by Apple, the permission of Terminal applies and stays. Terminal needs Full Disk Access once.
/// The launcher script copies the full output (with the machine-readable panel lines) to rip.log, which the
/// panel in the main window follows; Terminal itself shows the plain text and a compact percentage.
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
            let log = RipLog.logURL
            try Data().write(to: log)
            RipLog.shared.reset()

            let launcher = supportFolder.appendingPathComponent("Rip Discs.command")
            // tee and awk ignore Ctrl+C so that the last lines of a stopped rip still reach the log;
            // the script itself gets the signal and stops makemkvcon.
            let text = #"""
            #!/bin/bash
            export MAKEMKVCON=\#(quote(makemkvcon))
            export OUTDIR=\#(quote(inbox))
            export VOLUME=\#(quote(volume))
            export PANEL=1
            RIPLOG=\#(quote(log.path))
            : > "$RIPLOG"
            /bin/bash \#(quote(script.path)) \#(minLength) 2>&1 \
              | ( trap '' INT; exec /usr/bin/tee -a "$RIPLOG" ) \
              | ( trap '' INT; exec /usr/bin/awk '
                  /^@DISC /     { if (p) { printf "\n"; p = 0 }; print "Disc: " substr($0, 7); fflush(); next }
                  /^@PROGRESS / { printf "\r  %s %%   ", $2; p = 1; fflush(); next }
                  /^@/          { next }
                                { if (p) { printf "\n"; p = 0 }; print; fflush() }' )
            """#
            try text.write(to: launcher, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)

            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                alert("Terminal not found", "Open Terminal and run:\n\(launcher.path)")
                return
            }
            // Terminal opens behind RipRenamer.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.open([launcher], withApplicationAt: terminal, configuration: configuration)
            UserDefaults.standard.set(true, forKey: "ripPanelVisible")
        } catch {
            alert("Could not start ripping", error.localizedDescription)
        }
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

    var body: some View {
        Form {
            Section {
                TextField("makemkvcon path", text: $makemkvconPath, prompt: Text("Automatic"))
                LabeledContent("Found", value: RipLauncher.locate(override: makemkvconPath)?.path
                               ?? "Not found – install MakeMKV from makemkv.com")
                Stepper(value: $minLength, in: 0...7200, step: 60) {
                    LabeledContent("Skip titles shorter than", value: "\(minLength / 60) min")
                }
                LabeledContent("Rips go to", value: settings.inboxFolder.isEmpty ? "Not set (Folders tab)" : settings.inboxFolder)
            } header: {
                Text("Ripping")
            } footer: {
                Text("Choose File → Start MakeMKV… (⇧⌘R). The script runs in Terminal, which opens behind RipRenamer, and its output shows in a panel at the bottom of the main window (View → Show MakeMKV Panel, ⇧⌘M). It runs in Terminal because macOS asks for access to removable media for every disc when MakeMKV is started by another app: give Terminal Full Disk Access once (System Settings → Privacy & Security). Close the MakeMKV app while ripping. Each finished disc is ejected; Stop (or Ctrl+C in Terminal) ends it.")
            }
        }
        .formStyle(.grouped)
    }
}
