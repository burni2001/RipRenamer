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
        let small = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]
        let bold = [NSAttributedString.Key.font: NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize)]
        let credits = NSMutableAttributedString()
        func line(_ text: String, link: URL? = nil, attributes: [NSAttributedString.Key: Any] = small) {
            var attrs = attributes
            if let link { attrs[.link] = link }
            credits.append(NSAttributedString(string: text, attributes: attrs))
        }
        line("Created by Börni (burni2001)\n")
        line("github.com/burni2001/RipRenamer\n\n", link: URL(string: "https://github.com/burni2001/RipRenamer"))
        line("Data sources\n", attributes: bold)
        line("\(TheTVDB.attributionLead) ")
        line("\(TheTVDB.attributionCall)\n", link: TheTVDB.subscribe)
        line("thetvdb.com\n\n", link: URL(string: "https://thetvdb.com"))
        line("\(TMDB.attribution)\n")
        line("themoviedb.org", link: URL(string: "https://www.themoviedb.org"))
        credits.setAlignment(.center, range: NSRange(location: 0, length: credits.length))
        // Name, icon, version and copyright come from Info.plist, so nothing appears twice.
        NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
