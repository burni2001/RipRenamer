import SwiftUI
import AppKit

/// A checkbox in the header of a table's checkbox column ("check all / uncheck all").
/// SwiftUI table headers only show text, so the checkbox is an AppKit button placed on the table's
/// header view, over the narrow column with an empty title. Put it in the table's `.background`.
struct HeaderCheckbox: NSViewRepresentable {
    /// true: all checkable rows checked, false: none, nil: some.
    var state: Bool?
    var enabled: Bool
    var action: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.action = action
        coordinator.state = state
        coordinator.enabled = enabled
        // The table may not be in the window yet on the first update.
        DispatchQueue.main.async { coordinator.refresh() }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var anchor: NSView?
        weak var table: NSTableView?
        var action: (Bool) -> Void = { _ in }
        var state: Bool?
        var enabled = true
        private let button = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        private var observers: [NSObjectProtocol] = []

        override init() {
            super.init()
            button.allowsMixedState = true
            button.target = self
            button.action = #selector(clicked)
            button.toolTip = "Check All / Uncheck All"
            button.setAccessibilityLabel("Check All")
        }

        @objc private func clicked() {
            // Anything but "all checked" checks all; all checked unchecks all.
            let check = state != true
            state = check
            button.state = check ? .on : .off
            action(check)
        }

        func refresh() {
            if table == nil || button.superview !== table?.headerView { attach() }
            button.state = state == nil ? .mixed : (state! ? .on : .off)
            button.isEnabled = enabled
            position()
        }

        private func attach() {
            guard let anchor, let found = Self.nearestTable(from: anchor), let header = found.headerView else { return }
            if table !== found {
                for observer in observers { NotificationCenter.default.removeObserver(observer) }
                observers = []
                table = found
                let names: [(Notification.Name, AnyObject?)] = [
                    (NSTableView.columnDidResizeNotification, found),
                    (NSTableView.columnDidMoveNotification, found),
                    (NSView.frameDidChangeNotification, header),
                ]
                header.postsFrameChangedNotifications = true
                for (name, object) in names {
                    observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.position() }
                    })
                }
            }
            if button.superview !== header {
                button.removeFromSuperview()
                header.addSubview(button)
            }
        }

        func detach() {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            button.removeFromSuperview()
        }

        /// Over the checkbox column: the narrow one with an empty title.
        private func position() {
            guard let table, let header = table.headerView,
                  let index = table.tableColumns.firstIndex(where: { $0.title.isEmpty && (14...40).contains($0.width) })
            else { button.isHidden = true; return }
            button.isHidden = false
            let rect = header.headerRect(ofColumn: index)
            let size = button.fittingSize
            button.frame = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                  width: size.width, height: size.height).integral
        }

        /// The table next to the anchor view: the first one found going up from it.
        private static func nearestTable(from view: NSView) -> NSTableView? {
            var current: NSView? = view.superview
            while let container = current {
                if let table = firstTable(in: container) { return table }
                current = container.superview
            }
            return nil
        }

        private static func firstTable(in view: NSView) -> NSTableView? {
            var queue = [view]
            while !queue.isEmpty {
                let next = queue.removeFirst()
                if let table = next as? NSTableView, table.headerView != nil { return table }
                queue.append(contentsOf: next.subviews)
            }
            return nil
        }
    }
}
