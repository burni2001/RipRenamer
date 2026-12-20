import AppKit
import SwiftUI

/// Everything the main toolbar shows. ContentView computes it; the toolbar only updates its
/// existing items from it, it never adds or removes items when the state changes.
struct MainToolbarState: Equatable {
    var stopScan = false
    var scanEnabled = true
    var scanHelp = ""
    var stopMatch = false
    var matchEnabled = false
    var matchHighlighted = false
    var matchHelp = ""
    var moveToLibrary = false
    var undoEnabled = false
    var undoHelp = ""
    var reportEnabled = false
    var reportHelp = ""
    var applyEnabled = false
    var applyHighlighted = false
    var applyHelp = ""
    var libraryEnabled = true
    var ripAvailable = false
    var ripRunning = false
    var ripStopping = false
}

/// What the toolbar buttons do.
struct MainToolbarActions {
    var chooseFolder: () -> Void = {}
    var scan: () -> Void = {}
    var match: (_ rematchAll: Bool) -> Void = { _ in }
    var setMoveToLibrary: (Bool) -> Void = { _ in }
    var undo: () -> Void = {}
    var copyReport: (_ everything: Bool) -> Void = { _ in }
    var apply: () -> Void = {}
    var library: () -> Void = {}
    var startRip: () -> Void = {}
    var stopRip: () -> Void = {}
    var toggleDetails: () -> Void = {}
}

/// Puts the AppKit toolbar on the window that hosts this view.
/// An AppKit toolbar, because SwiftUI's customizable toolbar moved items around after a relaunch
/// or a state change and saved that order over the user's own.
struct MainToolbarHost: NSViewRepresentable {
    let state: MainToolbarState
    let actions: MainToolbarActions

    func makeCoordinator() -> MainToolbarController { MainToolbarController() }

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        view.controller = context.coordinator
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        context.coordinator.actions = actions
        context.coordinator.update(state)
    }

    final class HostView: NSView {
        weak var controller: MainToolbarController?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let controller, window.toolbar !== controller.toolbar else { return }
            window.toolbar = controller.toolbar
        }
    }
}

@MainActor
final class MainToolbarController: NSObject, NSToolbarDelegate {
    private enum ID {
        static let folder = NSToolbarItem.Identifier("folder")
        static let scan = NSToolbarItem.Identifier("scan")
        static let match = NSToolbarItem.Identifier("match")
        static let mode = NSToolbarItem.Identifier("mode")
        static let undo = NSToolbarItem.Identifier("undo")
        static let report = NSToolbarItem.Identifier("report")
        static let apply = NSToolbarItem.Identifier("apply")
        static let library = NSToolbarItem.Identifier("library")
        static let rip = NSToolbarItem.Identifier("rip")
        static let details = NSToolbarItem.Identifier("details")
    }

    /// Keep this list and order stable: macOS resets the user's customization when the default items change.
    private let defaultIDs: [NSToolbarItem.Identifier] = [
        ID.folder, ID.scan, .flexibleSpace, ID.match, ID.mode, ID.undo, ID.report, .space,
        ID.apply, ID.library, ID.rip, ID.details,
    ]
    private let buttonIDs: [NSToolbarItem.Identifier] = [
        ID.folder, ID.scan, ID.match, ID.mode, ID.undo, ID.report, ID.apply, ID.library, ID.rip, ID.details,
    ]

    let toolbar: NSToolbar
    var actions = MainToolbarActions()
    private var state = MainToolbarState()
    /// Live items by identifier; the palette asks for its own copies, which are configured the same way.
    private var items: [NSToolbarItem.Identifier: [NSToolbarItem]] = [:]

    override init() {
        toolbar = NSToolbar(identifier: "main")
        super.init()
        toolbar.delegate = self
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        toolbar.displayMode = .iconOnly
    }

    // MARK: NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { defaultIDs }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        buttonIDs + [.space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item: NSToolbarItem
        switch id {
        case ID.mode:
            let menuItem = NSMenuToolbarItem(itemIdentifier: id)
            let menu = NSMenu()
            for (tag, title) in ["Rename only", "Rename and move to library"].enumerated() {
                let entry = NSMenuItem(title: title, action: #selector(chooseMode(_:)), keyEquivalent: "")
                entry.target = self
                entry.tag = tag
                menu.addItem(entry)
            }
            menuItem.menu = menu
            menuItem.showsIndicator = true
            item = menuItem
        case ID.report:
            let menuItem = NSMenuToolbarItem(itemIdentifier: id)
            let menu = NSMenu()
            let unrecognized = NSMenuItem(title: "Copy Report of Unrecognized Files", action: #selector(copyUnrecognizedReport), keyEquivalent: "")
            let all = NSMenuItem(title: "Copy Report of All Files", action: #selector(copyFullReport), keyEquivalent: "")
            for entry in [unrecognized, all] { entry.target = self; menu.addItem(entry) }
            menuItem.menu = menu
            menuItem.showsIndicator = true
            // Clicking the button itself copies the report of the unrecognized files.
            menuItem.target = self
            menuItem.action = #selector(copyUnrecognizedReport)
            item = menuItem
        default:
            guard buttonIDs.contains(id) else { return nil }
            item = NSToolbarItem(itemIdentifier: id)
            item.target = self
            item.action = #selector(itemClicked(_:))
        }
        item.isBordered = true
        // Folder and Scan sit left of the window title, like before.
        item.isNavigational = id == ID.folder || id == ID.scan
        item.autovalidates = false
        configure(item)
        if flag { items[id, default: []].append(item) }
        return item
    }

    func toolbarWillAddItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }
        if !(items[item.itemIdentifier]?.contains { $0 === item } ?? false) {
            items[item.itemIdentifier, default: []].append(item)
        }
        configure(item)
    }

    func toolbarDidRemoveItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }
        items[item.itemIdentifier]?.removeAll { $0 === item }
    }

    // MARK: State

    func update(_ newState: MainToolbarState) {
        guard newState != state else { return }
        state = newState
        for list in items.values { for item in list { configure(item) } }
    }

    private func configure(_ item: NSToolbarItem) {
        let s = state
        switch item.itemIdentifier {
        case ID.folder:
            set(item, label: "Folder", symbol: "folder", help: "Scan a different folder", enabled: true)
        case ID.scan:
            set(item, label: s.stopScan ? "Stop" : "Scan", palette: "Scan", symbol: s.stopScan ? "stop.fill" : "arrow.clockwise",
                help: s.scanHelp, enabled: s.scanEnabled)
        case ID.match:
            set(item, label: s.stopMatch ? "Stop" : "Match", palette: "Match", symbol: s.stopMatch ? "stop.fill" : "wand.and.stars",
                help: s.matchHelp, enabled: s.matchEnabled, color: s.matchHighlighted ? .systemGreen : nil)
        case ID.mode:
            set(item, label: "Mode", symbol: "slider.horizontal.3",
                help: "What Apply does: rename only, or rename and move into the library", enabled: true)
            if let menu = (item as? NSMenuToolbarItem)?.menu, menu.items.count == 2 {
                menu.items[0].state = s.moveToLibrary ? .off : .on
                menu.items[1].state = s.moveToLibrary ? .on : .off
            }
        case ID.undo:
            set(item, label: "Undo", symbol: "arrow.uturn.backward", help: s.undoHelp, enabled: s.undoEnabled)
        case ID.report:
            set(item, label: "Report", symbol: "doc.on.clipboard", help: s.reportHelp, enabled: s.reportEnabled)
        case ID.apply:
            set(item, label: s.moveToLibrary ? "Move" : "Rename", palette: "Rename / Move", symbol: "checkmark.circle.fill",
                help: s.applyHelp, enabled: s.applyEnabled, color: s.applyHighlighted ? .systemGreen : nil)
        case ID.library:
            set(item, label: "Library", symbol: "books.vertical",
                help: "Rename movies and series in your library (⇧⌘L)", enabled: s.libraryEnabled)
        case ID.rip:
            let title = s.ripRunning ? "Stop MakeMKV" : "Start MakeMKV"
            let help = !s.ripAvailable ? "MakeMKV not found. Install it or set its path in Settings."
                : s.ripStopping ? "Stopping…" : title
            set(item, label: title, palette: "MakeMKV", symbol: s.ripRunning ? "stop.circle.fill" : "opticaldisc.fill", help: help,
                enabled: s.ripAvailable && !s.ripStopping, color: s.ripRunning ? .systemRed : .systemBlue,
                tintsBase: !s.ripRunning)
        case ID.details:
            set(item, label: "Details", symbol: "sidebar.right", help: "Show or hide the details panel", enabled: true)
        default:
            break
        }
    }

    /// Label, image, tooltip and state can change; the palette label stays fixed.
    private func set(_ item: NSToolbarItem, label: String, palette: String? = nil, symbol: String, help: String,
                     enabled: Bool, color: NSColor? = nil, tintsBase: Bool = false) {
        var image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        // Circle symbols are white on a colored disc; the disc symbol has no disc behind it, so its base itself gets the color.
        let layers: [NSColor] = tintsBase ? [color ?? .white, .white] : [.white, color ?? .white]
        if color != nil, let tinted = image?.withSymbolConfiguration(.init(paletteColors: layers)) {
            image = tinted
        }
        if item.label != label { item.label = label }
        item.paletteLabel = palette ?? label
        item.image = image
        item.toolTip = help
        item.isEnabled = enabled
    }

    // MARK: Actions

    @objc private func itemClicked(_ sender: NSToolbarItem) {
        switch sender.itemIdentifier {
        case ID.folder: actions.chooseFolder()
        case ID.scan: actions.scan()
        case ID.match: actions.match(NSEvent.modifierFlags.contains(.option))
        case ID.undo: actions.undo()
        case ID.apply: actions.apply()
        case ID.library: actions.library()
        case ID.rip: state.ripRunning ? confirmStopRip() : actions.startRip()
        case ID.details: actions.toggleDetails()
        default: break
        }
    }

    @objc private func chooseMode(_ sender: NSMenuItem) {
        actions.setMoveToLibrary(sender.tag == 1)
    }

    @objc private func copyUnrecognizedReport() { actions.copyReport(false) }
    @objc private func copyFullReport() { actions.copyReport(true) }

    private func confirmStopRip() {
        let alert = NSAlert()
        alert.messageText = "Stop MakeMKV?"
        alert.informativeText = "The disc currently being ripped is abandoned. Finished titles are kept."
        alert.addButton(withTitle: "Stop MakeMKV").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let stop = actions.stopRip
        if let window = toolbarWindow {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { stop() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            stop()
        }
    }

    private var toolbarWindow: NSWindow? { NSApp.windows.first { $0.toolbar === toolbar } }
}
