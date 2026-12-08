import SwiftUI
import AppKit
import RipRenamerCore

@main
struct RipRenamerApp: App {
    @State private var settings = AppSettings()
    @State private var model = ScanModel()

    init() {
        // Started via "swift run", the binary is no regular app yet: give it a Dock icon and focus.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("Rip Renamer") {
            ContentView()
                .environment(settings)
                .environment(model)
                .frame(minWidth: 1000, minHeight: 500)
                .onAppear { NSApplication.shared.activate() }
                .task { await Updater.checkAtLaunch(settings: settings) }
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Rip Renamer") { showAbout() }
                Button("Check for Updates…") { Task { await Updater.check(settings: settings, manual: true) } }
            }
            CommandGroup(after: .pasteboard) {
                Button("Copy Report of Unrecognized Files") { model.copyReport(scope: .needsAttention, settings: settings) }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(model.items.isEmpty)
            }
            CommandGroup(after: .newItem) {
                Button("Test Recognition on Library Samples") {
                    Task { await model.startBenchmark(settings: settings) }
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(model.isScanning || model.isMatching)
                Button("Scan Inbox") { Task { await model.scan(settings: settings) } }
                    .keyboardShortcut("r")
                    .disabled(model.isScanning)
            }
        }

        Settings {
            SettingsView()
                .environment(settings)
        }
    }

    private func showAbout() {
        let credits = NSMutableAttributedString(
            string: "Created by Börni (burni2001)\n\n\(TMDB.attribution)\n",
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]
        )
        credits.append(NSAttributedString(
            string: TheTVDB.attribution,
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                         .link: TheTVDB.subscribe]
        ))
        NSApplication.shared.orderFrontStandardAboutPanel(options: [
            .applicationName: "Rip Renamer",
            .credits: credits
        ])
    }
}
