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

/// Settings window, like Arc's: one toolbar tab (icon and title) per `SettingsTab`,
/// the tab's cards below. No sidebar, so no sidebar toggle in the title bar.
@MainActor
final class SettingsWindowController: NSWindowController {
    static let size = NSSize(width: 700, height: 620)
    let tabs = NSTabViewController()
    private let registry: SettingsPaneRegistry
    private let shownTabs: [SettingsTab]
    let selection: SettingsTabSelection

    init(registry: SettingsPaneRegistry) {
        self.registry = registry
        shownTabs = registry.tabs
        selection = SettingsTabSelection(selectedID: registry.tabs.first?.rawValue ?? "")
        // The window controller builds its own toolbar so every tab gets the same width.
        tabs.tabStyle = .unspecified
        for tab in shownTabs {
            let content = NSHostingController(rootView: SettingsTabView(tab: tab, registry: registry, selection: selection))
            content.sizingOptions = []
            content.view.frame = NSRect(origin: .zero, size: Self.size)
            content.title = tab.title  // the window shows the selected tab's title
            let item = NSTabViewItem(viewController: content)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.icon, accessibilityDescription: tab.title)
            item.identifier = tab.rawValue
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
        if let first = shownTabs.first { select(tab: first) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows the tab with this id, or the tab holding the section with this id, scrolled
    /// to that section. An unknown id changes nothing.
    func select(pane id: String) {
        guard let tab = registry.tab(for: id), shownTabs.contains(tab) else { return }
        // Before the switch: a tab shown for the first time reads it in onAppear.
        selection.focusedSectionID = SettingsTab(rawValue: id) == nil ? id : nil
        select(tab: tab)
    }

    private func select(tab: SettingsTab) {
        guard let index = shownTabs.firstIndex(of: tab) else { return }
        tabs.selectedTabViewItemIndex = index
        selection.selectedID = tab.rawValue
        tabs.title = tab.title  // the window title follows the content view controller
        window?.title = tab.title
    }
}

extension SettingsWindowController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        shownTabs.map { NSToolbarItem.Identifier($0.rawValue) }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    // No toolbarSelectableItemIdentifiers: the tab button draws its own selected state.

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tab = shownTabs.first(where: { $0.rawValue == identifier.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = tab.title  // overflow menu and accessibility only (icon-only mode)
        item.paletteLabel = tab.title
        item.toolTip = tab.title
        let button = SettingsTabButton(tab: tab, selection: selection) { [weak self] in
            self?.select(pane: tab.rawValue)
        }
        let host = NSHostingView(rootView: button)
        host.frame = NSRect(origin: .zero, size: SettingsTabButton.size)
        item.view = host
        return item
    }
}

/// One tab: its sections as cards in a scrolling column.
struct SettingsTabView: View {
    let tab: SettingsTab
    let registry: SettingsPaneRegistry
    let selection: SettingsTabSelection

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                ForEach(registry.sections(in: tab)) { section in
                    Section {
                        section.makeView()
                    } header: {
                        if let title = section.title {
                            // The scroll target: an id on the Section itself is not one on macOS.
                            SettingsSectionHeader(title: title, icon: section.icon).id(section.id)
                        }
                    } footer: {
                        if let footer = section.footer {
                            Text(footer).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .onAppear { scrollToFocusedSection(proxy) }
            .onChange(of: selection.focusedSectionID) { scrollToFocusedSection(proxy) }
        }
        .frame(width: SettingsWindowController.size.width, height: SettingsWindowController.size.height)
    }

    /// Every tab shares the selection, so only the tab that has the section scrolls and clears it.
    /// On the next turn, because onAppear runs before the form has a layout to scroll.
    private func scrollToFocusedSection(_ proxy: ScrollViewProxy) {
        Task {
            guard let id = selection.focusedSectionID,
                  registry.sections(in: tab).contains(where: { $0.id == id }) else { return }
            proxy.scrollTo(id, anchor: .top)
            selection.focusedSectionID = nil
        }
    }
}

/// General: where search, Auto-Archive and downloads went.
struct ProfileSettingsHint: View {
    let openProfiles: () -> Void

    var body: some View {
        HStack {
            Text("Manage your default search engine, Auto-Archive, and downloads in Profile Settings.")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Profile Settings", action: openProfiles)
        }
    }
}

struct SearchEngineSettingsView: View {
    let tabs: TabManager
    @State private var searchTemplate = ""

    private static let engines = [
        ("Google", "https://www.google.com/search?q=%s"),
        ("DuckDuckGo", "https://duckduckgo.com/?q=%s"),
        ("Bing", "https://www.bing.com/search?q=%s"),
        ("Kagi", "https://kagi.com/search?q=%s"),
    ]

    var body: some View {
        Picker("Search engine", selection: $searchTemplate) {
            ForEach(Self.engines, id: \.1) { Text($0.0).tag($0.1) }
            if !Self.engines.contains(where: { $0.1 == searchTemplate }) {
                Text("Custom").tag(searchTemplate)
            }
        }
        .onAppear { searchTemplate = tabs.searchTemplate }
        .onChange(of: searchTemplate) {
            tabs.searchTemplate = searchTemplate
            let value = searchTemplate
            Task { try? await tabs.store.setSetting(SettingKeys.searchTemplate, to: value) }
        }
    }
}

struct StartupSettingsView: View {
    let tabs: TabManager
    @State private var startup = StartupBehaviour.restore

    var body: some View {
        Picker("When opening Keystone", selection: $startup) {
            Text("Reopen the last tab").tag(StartupBehaviour.restore)
            Text("Start with a new tab").tag(StartupBehaviour.newTab)
        }
        .task {
            startup = (try? await tabs.store.setting(SettingKeys.startup, as: String.self)) ?? StartupBehaviour.restore
        }
        .onChange(of: startup) {
            let value = startup
            Task { try? await tabs.store.setSetting(SettingKeys.startup, to: value) }
        }
    }
}

struct InactiveTabsSettingsView: View {
    let tabs: TabManager
    @State private var idleMinutes = 30

    static let footer = """
    Tabs you haven't used for this long, and that aren't playing sound, are unloaded to save memory. \
    They reload when you open them.
    """

    var body: some View {
        Picker("Unload inactive tabs after", selection: $idleMinutes) {
            ForEach(IdleUnloadInterval.allCases) { Text($0.title).tag($0.rawValue) }
            if IdleUnloadInterval(rawValue: idleMinutes) == nil {
                Text(IdleUnloadInterval.customTitle(minutes: idleMinutes)).tag(idleMinutes)
            }
        }
        .onAppear { idleMinutes = tabs.idleUnloadMinutes }
        .onChange(of: idleMinutes) {
            tabs.idleUnloadMinutes = idleMinutes
            let value = idleMinutes
            Task { try? await tabs.store.setSetting(SettingKeys.idleUnloadMinutes, to: value) }
        }
    }
}
