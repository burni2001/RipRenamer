import SwiftUI
import AppKit
import RipRenamerCore

@main
struct RipRenamerApp: App {
    @State private var settings = AppSettings()
    @State private var model = ScanModel()
    @State private var ripMonitor = RipMonitor.shared
    @AppStorage("ripPanelVisible") private var ripPanelVisible = false

    init() {
        // Started via "swift run", the binary is no regular app yet: give it a Dock icon and focus.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("RipRenamer") {
            ContentView()
                .environment(settings)
                .environment(model)
                .frame(minWidth: 1000, minHeight: 500)
                .onAppear { NSApplication.shared.activate() }
                .task { await Updater.checkAtLaunch(settings: settings) }
        }
        .commands {
            ToolbarCommands()   // View > Show/Hide Toolbar, Customize Toolbar…
            CommandGroup(replacing: .appInfo) {
                Button("About RipRenamer") { showAbout() }
                Button("Check for Updates…") { Task { await Updater.check(settings: settings, manual: true) } }
            }
            CommandGroup(after: .pasteboard) {
                CopyReportCommand(model: model, settings: settings)
                Divider()
                CheckAllCommands(model: model)
                Divider()
                Button("Move to Trash") {
                    // Command-Backspace in a text field keeps its usual meaning: delete to line start.
                    if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
                        text.deleteToBeginningOfLine(nil)
                    } else {
                        model.moveToTrash(model.selection)
                    }
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.selection.isEmpty || !model.canTrash)
            }
            CommandGroup(after: .toolbar) {
                Button(ripPanelVisible ? "Hide MakeMKV Panel" : "Show MakeMKV Panel") { ripPanelVisible.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
            }
            CommandGroup(after: .newItem) {
                LibraryWindow.MenuItem(settings: settings)
                Button("Test Recognition on Library Samples") {
                    Task { await model.startBenchmark(settings: settings) }
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(model.isScanning || model.isMatching)
                Button("Start MakeMKV…") { RipLauncher.start(inbox: settings.inboxFolder) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(RipLauncher.locate(override: UserDefaults.standard.string(forKey: "makemkvconPath") ?? "") == nil
                              || ripMonitor.isRunning)
                Button("Stop MakeMKV") { ripMonitor.stop() }
                    .disabled(!ripMonitor.isRunning || ripMonitor.isStopping)
                Button("Scan Inbox") { model.startScan(settings: settings) }
                    .keyboardShortcut("r")
                    .disabled(model.isScanning)
                Button("Rematch All") { model.startMatch(settings: settings, rematchAll: true) }
                    .disabled(model.isScanning || model.isMatching || !model.hasMatchableItems)
                Button("Stop") { model.stop() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!((model.isScanning || model.isMatching) && model.canStop))
            }
        }

        Window("Rename Library", id: LibraryWindow.id) {
            LibraryView()
                .environment(settings)
                .environment(model)
                .frame(minWidth: 900, minHeight: 400)
        }
        .defaultSize(width: 1200, height: 650)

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
        enlargeAboutPanel(credits: credits)
    }

    /// The standard panel shows the credits in a small scrolling box. Makes the window as tall as the text
    /// needs and hides the scroll bar.
    private func enlargeAboutPanel(credits: NSAttributedString) {
        DispatchQueue.main.async {
            let panel = NSApplication.shared.windows.first(where: { $0 is NSPanel && Self.findCreditsView(in: $0.contentView) != nil })
            guard let window = panel, let scroll = Self.findCreditsView(in: window.contentView) else { return }
            let width: CGFloat = 400
            let needed = ceil(credits.boundingRect(with: NSSize(width: width - 24, height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading]).height) + 24
            scroll.hasVerticalScroller = false
            scroll.hasHorizontalScroller = false
            // The panel lays its views out with fixed constraints: change those of the credits box.
            var changed = false
            var view: NSView? = scroll
            while let current = view, current !== window.contentView?.superview {
                for constraint in current.constraints where constraint.firstItem === scroll || constraint.secondItem === scroll {
                    if constraint.firstAttribute == .height, constraint.secondItem == nil { constraint.constant = needed; changed = true }
                    if constraint.firstAttribute == .width, constraint.secondItem == nil { constraint.constant = width; changed = true }
                }
                view = current.superview
            }
            if !changed {
                scroll.translatesAutoresizingMaskIntoConstraints = false
                scroll.heightAnchor.constraint(equalToConstant: needed).isActive = true
                scroll.widthAnchor.constraint(equalToConstant: width).isActive = true
            }
            window.contentView?.layoutSubtreeIfNeeded()
            let size = window.contentView?.fittingSize ?? window.contentLayoutRect.size
            window.setContentSize(size)
        }
    }

    /// The scroll view that holds the credits text.
    private static func findCreditsView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, scroll.documentView is NSTextView { return scroll }
        for sub in view.subviews { if let found = findCreditsView(in: sub) { return found } }
        return nil
    }
}

/// The "Rename Library" window and its menu item.
enum LibraryWindow {
    static let id = "library"

    /// File > Rename Library…: asks for the folder, then opens the window.
    struct MenuItem: View {
        let settings: AppSettings
        @Environment(\.openWindow) private var openWindow

        var body: some View {
            Button("Rename Library…") {
                if LibraryModel.shared.chooseFolder(settings: settings) { openWindow(id: LibraryWindow.id) }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(LibraryModel.shared.isWorking)
        }
    }
}

/// ⇧⌘C: the report of unrecognized files, or in the "Rename Library" window its preview.
private struct CopyReportCommand: View {
    let model: ScanModel
    let settings: AppSettings
    @FocusedValue(\.libraryWindowActive) private var libraryActive

    var body: some View {
        if libraryActive == true {
            Button("Copy Rename Preview") { LibraryModel.shared.copyReport() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(LibraryModel.shared.isEmpty)
        } else {
            Button("Copy Report of Unrecognized Files") { model.copyReport(scope: .needsAttention, settings: settings) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.items.isEmpty)
        }
    }
}

/// Edit > Check All / Uncheck All for the active window's table.
private struct CheckAllCommands: View {
    let model: ScanModel
    @FocusedValue(\.libraryWindowActive) private var libraryActive

    var body: some View {
        let library = libraryActive == true
        Button("Check All") {
            if library { LibraryModel.shared.setAllIncluded(true) } else { model.setAllIncluded(true) }
        }
        .keyboardShortcut("a", modifiers: [.command, .option])
        .disabled(library ? LibraryModel.shared.isEmpty : !model.hasCheckableItems)
        Button("Uncheck All") {
            if library { LibraryModel.shared.setAllIncluded(false) } else { model.setAllIncluded(false) }
        }
        .keyboardShortcut("a", modifiers: [.command, .option, .shift])
        .disabled(library ? LibraryModel.shared.isEmpty : !model.hasCheckableItems)
    }
}
