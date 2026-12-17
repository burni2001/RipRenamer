import AppKit
import ObjectiveC

/// SwiftUI lists every `ToolbarSpacer` of the default set as its own allowed item, so the
/// Customize Toolbar palette shows "Space" once per group gap. This filters repeated space
/// identifiers out of the allowed items. The default items stay unchanged, so saved
/// customizations keep matching. Does nothing if SwiftUI's delegate class or method changes.
enum ToolbarPaletteFix {
    private static var installed = false

    static func install() {
        guard !installed, let cls = NSClassFromString("SwiftUI.ToolbarPlatformDelegate") else { return }
        let selector = #selector(NSToolbarDelegate.toolbarAllowedItemIdentifiers(_:))
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        installed = true

        typealias Original = @convention(c) (AnyObject, Selector, NSToolbar) -> NSArray
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let filtered: @convention(block) (AnyObject, NSToolbar) -> NSArray = { delegate, toolbar in
            let ids = original(delegate, selector, toolbar)
            let spaces: Set<String> = [NSToolbarItem.Identifier.space.rawValue, NSToolbarItem.Identifier.flexibleSpace.rawValue]
            var seen = Set<String>()
            let result = ids.filter { item in
                guard let id = item as? String, spaces.contains(id) else { return true }
                return seen.insert(id).inserted
            }
            return result as NSArray
        }
        method_setImplementation(method, imp_implementationWithBlock(filtered))
    }
}
