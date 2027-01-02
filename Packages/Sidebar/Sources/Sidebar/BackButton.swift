import AppKit
import AppShell
import DesignSystem
import EngineKit
import SwiftUI

/// The header's Back button: a click goes back one page (⌘-click opens it in a background
/// tab); holding it lists the tab's previous pages. AppKit, so the menu can take over the held mouse.
/// Turn it off with `.disabled(_:)`: SwiftUI sets an NSControl's `isEnabled` from
/// the environment after `updateNSView`, so a value set there would not last.
/// The header sets how a disabled button looks (`SidebarHeader.navState`).
struct BackButton: NSViewRepresentable {
    let tabs: TabManager

    func makeCoordinator() -> Coordinator { Coordinator(tabs: tabs) }

    func makeNSView(context: Context) -> ChromeButton {
        // Forward's glyph mirrored, in `ChromeButton`'s own secondary colour like the rest of the row.
        let button = ChromeButton(symbol: "arrow.left", label: "Back",
                                  size: ChromeIconButton.defaultSize.width, pointSize: SidebarHeader.navGlyphSize)
        // The header dims every disabled nav button by the same opacity; don't dim twice.
        (button.cell as? NSButtonCell)?.imageDimsWhenDisabled = false
        button.target = context.coordinator
        button.action = #selector(Coordinator.goBack)
        button.onHold = { [weak button, weak coordinator = context.coordinator] in
            guard let button else { return }
            coordinator?.showHistory(from: button)
        }
        return button
    }

    func updateNSView(_ button: ChromeButton, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ChromeButton, context: Context) -> CGSize? {
        ChromeIconButton.defaultSize
    }

    @MainActor
    final class Coordinator: NSObject {
        static let maximumEntries = 10
        static let maximumTitleLength = 60
        private static let iconSize = NSSize(width: 16, height: 16)
        private static let menuGap: CGFloat = 4
        private let tabs: TabManager

        init(tabs: TabManager) { self.tabs = tabs }

        @objc func goBack() { SidebarHeader.navigate(.back, in: tabs) }

        func showHistory(from button: ChromeButton) {
            guard let tab = tabs.activeTab else { return }
            Task {
                let entries = await tab.backHistory()
                // From the run loop, not this task: an open menu would otherwise hold up
                // the main queue, and with it every other main-actor task.
                let showMenu: @MainActor () -> Void = { self.popUpMenu(of: entries, in: tab, from: button) }
                RunLoop.main.perform { MainActor.assumeIsolated { showMenu() } }
            }
        }

        private func popUpMenu(of entries: [NavigationEntry], in tab: any EngineTab, from button: ChromeButton) {
            // The tab or the sidebar may have changed while the engine answered.
            guard !entries.isEmpty, tabs.activeTab === tab, button.window != nil else { return }
            button.isActive = true
            defer { button.isActive = false }
            let menuTop = button.isFlipped ? button.bounds.maxY + Self.menuGap : -Self.menuGap
            Self.menu(for: entries, in: tab, favicons: tabs.favicons).popUp(positioning: nil, at: NSPoint(x: 0, y: menuTop), in: button)
        }

        /// The nearest entries, each going straight to its page.
        static func menu(for entries: [NavigationEntry], in tab: any EngineTab,
                         favicons: FaviconCache = .shared) -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for entry in entries.prefix(maximumEntries) {
                let item = ClosureMenuItem(title: title(for: entry)) { tab.goBack(to: entry) }
                item.toolTip = entry.url.absoluteString
                item.image = icon(for: entry, favicons: favicons)
                menu.addItem(item)
            }
            return menu
        }

        private static func title(for entry: NavigationEntry) -> String {
            let title = entry.title.isEmpty ? entry.url.absoluteString : entry.title
            return title.count > maximumTitleLength ? title.prefix(maximumTitleLength) + "\u{2026}" : title
        }

        private static func icon(for entry: NavigationEntry, favicons: FaviconCache) -> NSImage? {
            let cached = favicons.image(for: nil, page: entry.url.absoluteString)
            let image = cached ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
            // A copy: the cached image is shared with the sidebar and command bar.
            let icon = image?.copy() as? NSImage
            icon?.size = iconSize
            return icon
        }
    }
}
