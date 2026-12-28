import AppKit
import AppShell
import SwiftUI

/// Import spaces, pinned tabs, folders, favorites, bookmarks and history from
/// Arc, Zen and Chrome (Phase 15). Importing again brings across only what is new.
@MainActor
public struct ImportersFeature: KeystoneFeature {
    public static let id = "importers"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        ImportComponents(tabs: shell.tabManager).install(in: registry)
    }
}

/// Kept alive by the closures it installs.
@MainActor
final class ImportComponents {
    let controller: ImportController
    private var window: NSWindow?

    init(tabs: TabManager) {
        controller = ImportController(tabs: tabs)
    }

    func install(in registry: FeatureRegistry) {
        registry.keepAlive(self)
        registry.settingsPanes.register(SettingsSection(id: "import", tab: .general, title: "Import",
                                                        icon: "square.and.arrow.down", order: 20) { [weak self] in
            ImportSettingsRow { self?.showWindow() }
        })
        registry.commands.register(Command(id: "import.browser", title: "Import from Another Browser…",
                                           keywords: ["import", "arc", "zen", "chrome", "migrate", "bookmarks"],
                                           menu: .file, menuGroup: 3) { [weak self] in self?.showWindow() })
    }

    func showWindow() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 520),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "Import from Another Browser"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ImportView(controller: controller))
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        (NSApp as NSApplication?)?.activate()
    }
}
