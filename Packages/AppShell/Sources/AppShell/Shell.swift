import AppKit
import BrowserCore
import EngineKit

/// The running browser: store, engine, TabManager, window and registries.
///
/// The app creates one at launch, installs features into `registry`, then calls
/// `showWindow()`.
@MainActor
public final class Shell {
    public let store: BrowserStore
    public let engine: any Engine
    public let tabManager: TabManager
    public let registry: FeatureRegistry
    public let addressBar = AddressBarModel()
    public var overlays: OverlayHost { registry.overlays }
    public private(set) var windowController: MainWindowController?
    private var settingsController: SettingsWindowController?
    private var popups: [ObjectIdentifier: PopupWindowController] = [:]
    /// The store is loaded and the window is up.
    public private(set) var isReady = false
    private var pendingExternalLinks: [ExternalLink] = []

    public init(store: BrowserStore, engine: any Engine, engineStorageRoot: URL, registry: FeatureRegistry = FeatureRegistry()) {
        self.store = store
        self.engine = engine
        self.registry = registry
        tabManager = TabManager(store: store, engine: engine, engineStorageRoot: engineStorageRoot)
        registry.shell = self
        tabManager.popupPresenter = { [weak self] popup, request in self?.presentPopup(popup, request: request) }
        tabManager.onTabClosed = { [weak self] tab in self?.popupClosed(tab) }
        registerBuiltInCommands()
        registerBuiltInSettings()
        registry.commands.onChange = { [weak self] in self?.rebuildMenu() }
    }

    /// Loads state, opens the window and starts background housekeeping.
    public func showWindow() async {
        await tabManager.start()
        let controller = MainWindowController(shell: self)
        windowController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        tabManager.startHousekeeping()
        isReady = true
        let pending = pendingExternalLinks
        pendingExternalLinks = []
        openExternal(pending)
        // Nothing open: start with a new tab (the command bar when installed).
        if tabManager.activeTab == nil, pending.isEmpty { registry.commands.perform("tab.new") }
    }

    /// The main menu built from the command registry.
    public func rebuildMenu() {
        // No NSApplication yet (tests, early launch): nothing to rebuild.
        guard let app = NSApp as NSApplication? else { return }
        app.mainMenu = registry.shortcuts.makeMainMenu()
    }

    /// Saves pending state, then quits.
    public func quit() {
        if let frame = windowController?.window?.frame {
            tabManager.updateWindowGeometry(frame: frame, sidebarWidth: nil)
        }
        Task {
            await tabManager.saveNow()
            NSApp.terminate(nil)
        }
    }

    // MARK: Links from other apps

    /// Opens links from other apps where `registry.externalLinks` says.
    /// Links that arrive before `showWindow()` has finished wait for it.
    public func openExternal(_ links: [ExternalLink]) {
        guard isReady else {
            pendingExternalLinks += links
            return
        }
        for link in links {
            switch registry.externalLinks.destination(for: link) {
            case .quickWindow:
                registry.externalLinks.presentQuickWindow?(link)
            case .currentSpace:
                Task { await tabManager.openTab(link.url) }
                bringWindowForward()
            case .space(let space):
                Task {
                    await tabManager.switchToSpace(space, restoringSelection: false)
                    await tabManager.openTab(link.url)
                }
                bringWindowForward()
            }
        }
    }

    private func bringWindowForward() {
        windowController?.window?.makeKeyAndOrderFront(nil)
        (NSApp as NSApplication?)?.activate()
    }

    /// Opens Settings, on the pane with this id when given (else wherever it was).
    public func showSettings(pane: String? = nil) {
        if settingsController == nil { settingsController = SettingsWindowController(registry: registry.settingsPanes) }
        if let pane { settingsController?.select(pane: pane) }
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Popups

    private func presentPopup(_ popup: any EngineTab, request: PopupRequest) {
        let controller = PopupWindowController(tab: popup, request: request, parent: windowController?.window)
        popups[ObjectIdentifier(popup)] = controller
        controller.onClose = { [weak self] in self?.popups[ObjectIdentifier(popup)] = nil }
        controller.showWindow(nil)
    }

    private func popupClosed(_ tab: any EngineTab) {
        popups.removeValue(forKey: ObjectIdentifier(tab))?.closeAfterPageClosed()
    }

    // MARK: Built-ins

    private func registerBuiltInCommands() {
        let tabs = tabManager
        let address = addressBar
        let commands: [Command] = [
            Command(id: "app.settings", title: "Settings…", shortcut: KeyboardShortcut(","), menu: .app) { [weak self] in
                self?.showSettings()
            },
            Command(id: "app.quit", title: "Quit Keystone", shortcut: KeyboardShortcut("q"), menu: .app,
                    menuGroup: ShortcutRegistry.trailingGroup) { [weak self] in
                self?.quit()
            },
            Command(id: "tab.new", title: "New Tab", keywords: ["open"], shortcut: KeyboardShortcut("t"), menu: .file) {
                address.focus(newTab: true)
            },
            Command(id: "tab.close", title: "Close Tab", shortcut: KeyboardShortcut("w"), menu: .file, menuGroup: 1,
                    isEnabled: { tabs.activeItemID != nil },
                    action: { Task { await tabs.closeActive() } }),
            Command(id: "address.focus", title: "Open Location…", keywords: ["url", "address"],
                    shortcut: KeyboardShortcut("l"), menu: .file) {
                address.focus(newTab: false)
            },
            Command(id: "page.reload", title: "Reload Page", shortcut: KeyboardShortcut("r"), menu: .view,
                    isEnabled: { tabs.activeTab != nil },
                    action: { tabs.activeTab?.reload() }),
            Command(id: "page.reloadIgnoringCache", title: "Reload Without Cache", keywords: ["hard reload", "force refresh"],
                    shortcut: KeyboardShortcut("r", modifiers: [.command, .shift]), menu: .view,
                    isEnabled: { tabs.activeTab != nil },
                    action: { tabs.activeTab?.reload(ignoringCache: true) }),
            Command(id: "page.back", title: "Back", shortcut: KeyboardShortcut("["),
                    alternateShortcuts: [KeyboardShortcut(KeyboardShortcut.leftArrowKey)], menu: .history,
                    isEnabled: { tabs.activeTab?.state.canGoBack == true },
                    action: { tabs.activeTab?.goBack() }),
            Command(id: "page.forward", title: "Forward", shortcut: KeyboardShortcut("]"), menu: .history,
                    isEnabled: { tabs.activeTab?.state.canGoForward == true },
                    action: { tabs.activeTab?.goForward() }),
            Command(id: "sidebar.toggle", title: "Toggle Sidebar", keywords: ["hide", "show"],
                    shortcut: KeyboardShortcut("s"), menu: .view, menuGroup: 2) { [weak self] in
                guard let window = self?.windowController else { return }
                window.setSidebarHidden(!window.isSidebarHidden)
            },
            Command(id: "page.devtools", title: "Developer Tools", keywords: ["inspect"],
                    shortcut: KeyboardShortcut("i", modifiers: [.command, .option]), menu: .view, menuGroup: 1,
                    isEnabled: { tabs.activeTab != nil },
                    action: { tabs.activeTab?.toggleDevTools() }),
        ]
        commands.forEach(registry.commands.register)
    }

    private func registerBuiltInSettings() {
        let tabs = tabManager
        registry.settingsPanes.register(SettingsPane(id: "general", title: "General", icon: "gearshape", order: 0) {
            GeneralSettingsView(tabs: tabs)
        })
    }
}
