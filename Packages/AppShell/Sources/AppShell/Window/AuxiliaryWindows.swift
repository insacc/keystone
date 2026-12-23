import AppKit
import EngineKit
import SwiftUI

/// A page-opened popup (OAuth sign-in, payment) in a small native window.
@MainActor
final class PopupWindowController: NSWindowController, NSWindowDelegate {
    private let tab: any EngineTab
    var onClose: (() -> Void)?
    private var closingFromPage = false

    init(tab: any EngineTab, request: PopupRequest, parent: NSWindow?) {
        self.tab = tab
        var size = request.requestedFrame?.size ?? CGSize(width: 500, height: 640)
        if size.width < 200 || size.height < 200 { size = CGSize(width: 500, height: 640) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = request.url?.host() ?? "Popup"
        window.isReleasedWhenClosed = false
        tab.view.frame = NSRect(origin: .zero, size: size)
        tab.view.autoresizingMask = [.width, .height]
        window.contentView = tab.view
        if let parent {
            let origin = NSPoint(x: parent.frame.midX - size.width / 2, y: parent.frame.midY - size.height / 2)
            window.setFrameOrigin(origin)
        } else {
            window.center()
        }
        super.init(window: window)
        window.delegate = self
        tab.setHidden(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The page closed itself (window.close() after sign-in).
    func closeAfterPageClosed() {
        closingFromPage = true
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if !closingFromPage { tab.close() }
        onClose?()
    }
}

/// Settings window, like Arc's: one toolbar tab (icon and title) per registered pane,
/// the pane below. No sidebar, so no sidebar toggle in the title bar.
@MainActor
final class SettingsWindowController: NSWindowController {
    /// Wide enough for a dozen fixed-width toolbar tabs (`SettingsTabButton.size`)
    /// without an overflow menu.
    static let size = NSSize(width: 980, height: 520)
    let tabs = NSTabViewController()
    private let panes: [SettingsPane]
    private let selection: SettingsTabSelection

    init(registry: SettingsPaneRegistry) {
        panes = registry.panes
        selection = SettingsTabSelection(selectedID: registry.panes.first?.id ?? "")
        // The window controller builds its own toolbar so every tab gets the same width.
        tabs.tabStyle = .unspecified
        for pane in registry.panes {
            let content = NSHostingController(rootView: SettingsPaneView(pane: pane))
            content.sizingOptions = []
            content.view.frame = NSRect(origin: .zero, size: Self.size)
            content.title = pane.title  // the window shows the selected pane's title
            let item = NSTabViewItem(viewController: content)
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.icon, accessibilityDescription: pane.title)
            item.identifier = pane.id
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let toolbar = NSToolbar(identifier: "KeystoneSettingsToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly  // the item view draws its own label
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar
        window.toolbarStyle = .preference  // centres the items
        window.setContentSize(Self.size)
        window.center()
        if !panes.isEmpty { select(index: 0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows the pane with this id; an unknown id changes nothing.
    func select(pane id: String) {
        guard let index = panes.firstIndex(where: { $0.id == id }) else { return }
        select(index: index)
    }

    private func select(index: Int) {
        let pane = panes[index]
        tabs.selectedTabViewItemIndex = index
        selection.selectedID = pane.id
        tabs.title = pane.title  // the window title follows the content view controller
        window?.title = pane.title
    }
}

extension SettingsWindowController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        panes.map { NSToolbarItem.Identifier($0.id) }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    // No toolbarSelectableItemIdentifiers: the tab button draws its own selected state.

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = panes.first(where: { $0.id == identifier.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = pane.title  // overflow menu and accessibility only (icon-only mode)
        item.paletteLabel = pane.title
        item.toolTip = pane.title
        let button = SettingsTabButton(pane: pane, selection: selection) { [weak self] in
            self?.select(pane: pane.id)
        }
        let host = NSHostingView(rootView: button)
        host.frame = NSRect(origin: .zero, size: SettingsTabButton.size)
        item.view = host
        return item
    }
}

/// One pane, top-left aligned with even margins.
struct SettingsPaneView: View {
    let pane: SettingsPane

    var body: some View {
        // Panes are Forms or stacks that scroll themselves where they need to.
        pane.makeView()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(24)
            .frame(width: SettingsWindowController.size.width, height: SettingsWindowController.size.height)
    }
}

/// AppShell's own settings.
struct GeneralSettingsView: View {
    let tabs: TabManager
    @State private var searchTemplate = ""
    @State private var idleMinutes = 30
    @State private var startup = StartupBehaviour.restore

    private static let engines = [
        ("Google", "https://www.google.com/search?q=%s"),
        ("DuckDuckGo", "https://duckduckgo.com/?q=%s"),
        ("Bing", "https://www.bing.com/search?q=%s"),
        ("Kagi", "https://kagi.com/search?q=%s"),
    ]

    var body: some View {
        Form {
            Section {
                Picker("Search engine", selection: $searchTemplate) {
                    ForEach(Self.engines, id: \.1) { Text($0.0).tag($0.1) }
                    if !Self.engines.contains(where: { $0.1 == searchTemplate }) {
                        Text("Custom").tag(searchTemplate)
                    }
                }
                Picker("On launch", selection: $startup) {
                    Text("Reopen the last tab").tag(StartupBehaviour.restore)
                    Text("Start with a new tab").tag(StartupBehaviour.newTab)
                }
            }
            Section {
                Picker("Unload inactive tabs after", selection: $idleMinutes) {
                    ForEach(IdleUnloadInterval.allCases) { Text($0.title).tag($0.rawValue) }
                    if IdleUnloadInterval(rawValue: idleMinutes) == nil {
                        Text(IdleUnloadInterval.customTitle(minutes: idleMinutes)).tag(idleMinutes)
                    }
                }
            } footer: {
                Text("""
                Tabs you haven't used for this long, and that aren't playing sound, are unloaded to save memory. \
                They reload when you open them.
                """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                DefaultBrowserRow()
            }
        }
        .formStyle(.grouped)
        .onAppear {
            searchTemplate = tabs.searchTemplate
            idleMinutes = tabs.idleUnloadMinutes
        }
        .task {
            startup = (try? await tabs.store.setting(SettingKeys.startup, as: String.self)) ?? StartupBehaviour.restore
        }
        .onChange(of: startup) {
            let value = startup
            Task { try? await tabs.store.setSetting(SettingKeys.startup, to: value) }
        }
        .onChange(of: searchTemplate) {
            tabs.searchTemplate = searchTemplate
            let value = searchTemplate
            Task { try? await tabs.store.setSetting(SettingKeys.searchTemplate, to: value) }
        }
        .onChange(of: idleMinutes) {
            tabs.idleUnloadMinutes = idleMinutes
            let value = idleMinutes
            Task { try? await tabs.store.setSetting(SettingKeys.idleUnloadMinutes, to: value) }
        }
    }
}
