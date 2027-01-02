import AppKit
import BrowserCore
import EngineKit

/// The running browser: store, engine, TabManager, windows and registries.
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
    /// Open browser windows, oldest first.
    private(set) var windowControllers: [MainWindowController] = []
    /// The browser window commands act on: the one that was key last.
    public var windowController: MainWindowController? { controller(of: tabManager.currentSession) }
    private var settingsController: SettingsWindowController?
    private var popups: [ObjectIdentifier: PopupWindowController] = [:]
    /// The store is loaded and the window is up.
    public private(set) var isReady = false
    private var pendingExternalLinks: [ExternalLink] = []

    /// This shell is an incognito session: everything it keeps lives in memory.
    public let isIncognito: Bool
    /// Opens and ends incognito sessions; set on the normal shell and on the session's.
    var incognito: IncognitoController?
    /// The menu bar runs this shell's commands.
    var ownsMenuBar: Bool
    /// The last window was closed while an incognito window was open: it waits off screen.
    private(set) var isWindowHidden = false
    /// `tearDown()` ran.
    private var isTornDown = false
    /// Puts a window on screen, and ends the app. Replaced in tests, which must do neither.
    var present: (NSWindowController) -> Void = { controller in
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }
    var terminate: () -> Void = { NSApp.terminate(nil) }

    public init(store: BrowserStore, engine: any Engine, engineStorageRoot: URL,
                registry: FeatureRegistry = FeatureRegistry(), isIncognito: Bool = false) {
        self.store = store
        self.engine = engine
        self.registry = registry
        self.isIncognito = isIncognito
        ownsMenuBar = !isIncognito
        tabManager = TabManager(store: store, engine: engine, engineStorageRoot: engineStorageRoot,
                                isIncognito: isIncognito)
        registry.shell = self
        tabManager.popupPresenter = { [weak self] popup, request in self?.presentPopup(popup, request: request) }
        tabManager.onTabClosed = { [weak self] tab in self?.popupClosed(tab) }
        registerBuiltInCommands()
        registerBuiltInSettings()
        registry.commands.onChange = { [weak self] in self?.rebuildMenu() }
    }

    /// Loads state, opens the window and starts background housekeeping. The window goes
    /// beside `opener` when given, else where it was last.
    public func showWindow(cascadingFrom opener: NSWindow? = nil) async {
        await tabManager.start()
        let controller = addWindow(tabManager.primarySession)
        if let opener {
            let screen = opener.screen ?? NSScreen.main
            controller.window?.setFrame(MainWindowController.cascadedFrame(from: opener.frame, within: screen?.visibleFrame),
                                        display: false)
        }
        present(controller)
        tabManager.startHousekeeping()
        isReady = true
        let pending = pendingExternalLinks
        pendingExternalLinks = []
        openExternal(pending)
        // Nothing open: start with a new tab (the command bar when installed).
        if tabManager.activeTab == nil, pending.isEmpty { registry.commands.perform("tab.new") }
    }

    // MARK: Windows

    /// Opens another browser window on the focused window's space, ready for a new tab.
    /// A hidden window comes back instead.
    public func newWindow() async {
        guard !showHiddenWindow() else { return }
        let session = await tabManager.makeSession(showing: tabManager.activeSpaceID)
        guard !isTornDown else { return }  // the incognito session ended meanwhile
        let controller = addWindow(session)
        present(controller)
        windowBecameKey(controller)  // in the background no window becomes key by itself
        registry.commands.perform("tab.new")
    }

    /// The controller of a session's window, not yet on screen.
    func addWindow(_ session: WindowSession) -> MainWindowController {
        let controller = MainWindowController(shell: self, session: session)
        windowControllers.append(controller)
        if isIncognito { controller.applyIncognitoStyle() }
        return controller
    }

    private func controller(of session: WindowSession) -> MainWindowController? {
        windowControllers.first { $0.session === session } ?? windowControllers.first
    }

    /// Commands, the Library and overlays follow the browser window in use.
    func windowBecameKey(_ controller: MainWindowController) {
        isWindowHidden = false
        incognito?.takeMenuBar(self)
        guard let session = controller.session, let window = controller.window,
              session !== tabManager.currentSession || overlays.window !== window else { return }
        registry.library.close()
        tabManager.makeCurrent(session)
        attachOverlays(to: controller)
    }

    /// Whether the window may close. Closing the last one quits (after saving) instead, or
    /// only hides it while an incognito window is open.
    func windowShouldClose(_ controller: MainWindowController) -> Bool {
        guard windowControllers.count <= 1 else { return true }
        if isIncognito { return incognito?.lastWindowShouldClose() ?? true }
        if incognito?.isOpen == true {
            hideLastWindow(controller)
            return false
        }
        quit()
        return false
    }

    func windowWillClose(_ controller: MainWindowController) {
        if isIncognito, windowControllers.count == 1, windowControllers[0] === controller {
            windowControllers = []
            incognito?.sessionEnded()
            return
        }
        guard windowControllers.count > 1, let session = controller.session,
              windowControllers.contains(where: { $0 === controller }) else { return }
        if session === tabManager.currentSession { registry.library.close() }
        let wasPrimary = session === tabManager.primarySession
        windowControllers.removeAll { $0 === controller }
        tabManager.removeSession(session)
        if overlays.window === controller.window, let next = windowController { attachOverlays(to: next) }
        // The oldest window left is the saved one from now on.
        if wasPrimary { saveGeometry(of: tabManager.primarySession) }
    }

    func attachOverlays(to controller: MainWindowController) {
        guard let window = controller.window else { return }
        overlays.attach(to: window) { [weak root = controller.root] in root?.pageFrameInWindow ?? .zero }
    }

    private func saveGeometry(of session: WindowSession) {
        guard let controller = controller(of: session), let frame = controller.window?.frame else { return }
        tabManager.updateWindowGeometry(frame: frame, sidebarWidth: Double(controller.rememberedSidebarWidth))
    }

    /// The main menu built from the command registry.
    public func rebuildMenu() {
        // No NSApplication yet (tests, early launch): nothing to rebuild.
        guard ownsMenuBar, let app = NSApp as NSApplication? else { return }
        app.mainMenu = registry.shortcuts.makeMainMenu()
    }

    /// Saves pending state, then quits.
    public func quit() {
        if let frame = controller(of: tabManager.primarySession)?.window?.frame {
            tabManager.updateWindowGeometry(frame: frame, sidebarWidth: nil)
        }
        Task {
            await tabManager.saveNow()
            terminate()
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
                // First, so the Quick Window ends up in front. With the browser window still
                // hidden, closing the last incognito window would quit under the Quick Window.
                showHiddenWindow()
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
        isWindowHidden = false
        if let windowController { present(windowController) }
        (NSApp as NSApplication?)?.activate()
    }

    /// Opens Settings on the tab with this id, or scrolled to the section with this id
    /// (else wherever it was).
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
        present(controller)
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
            Command(id: "window.new", title: "New Window", shortcut: KeyboardShortcut("n"), menu: .file,
                    isEnabled: { [weak self] in self?.isReady == true },
                    action: { [weak self] in Task { await self?.newWindow() } }),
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
        let settings = registry.settingsPanes
        let defaultBrowser = DefaultBrowserStatus()
        settings.register(SettingsSection(id: "defaultBrowser", tab: .general, order: 0) {
            DefaultBrowserCallout(status: defaultBrowser)
        })
        settings.register(SettingsSection(id: "profileSettingsHint", tab: .general, order: 1) { [weak self] in
            ProfileSettingsHint { self?.showSettings(pane: SettingsTab.profiles.rawValue) }
        })
        settings.register(SettingsSection(id: "search", tab: .profiles, title: "Default Search Engine",
                                          icon: "magnifyingglass", order: 10) {
            SearchEngineSettingsView(tabs: tabs)
        })
        settings.register(SettingsSection(id: "startup", tab: .advanced, title: "Startup", icon: "power", order: 0) {
            StartupSettingsView(tabs: tabs)
        })
        settings.register(SettingsSection(id: "inactiveTabs", tab: .advanced, title: "Inactive Tabs", icon: "moon.zzz",
                                          order: 10, footer: InactiveTabsSettingsView.footer) {
            InactiveTabsSettingsView(tabs: tabs)
        })
    }
}

// MARK: - Incognito sessions

extension Shell {
    /// Takes the last window off screen, its state saved, while an incognito window stays open.
    /// Its pages stay open too, like those of a closed second window.
    private func hideLastWindow(_ controller: MainWindowController) {
        overlays.hideAll()
        registry.library.close()
        controller.window?.orderOut(nil)
        isWindowHidden = true
        incognito?.giveMenuBarToSession()
        Task { await tabManager.saveNow() }
    }

    /// Brings the hidden window back. False when none is hidden.
    @discardableResult
    private func showHiddenWindow() -> Bool {
        guard isWindowHidden, let hidden = windowController else { return false }
        present(hidden)
        windowBecameKey(hidden)  // in the background no window becomes key by itself
        return true
    }

    /// Selects a tab, in the window showing it if there is one, and brings that window forward.
    func reveal(_ id: SidebarItemID) async {
        let session = tabManager.session(showing: id) ?? tabManager.currentSession
        await tabManager.activate(id, in: session)
        guard let controller = controller(of: session) else { return }
        present(controller)
        (NSApp as NSApplication?)?.activate()
    }

    /// Ends an incognito session: closes its pages and erases what it kept.
    func tearDown() {
        guard isIncognito, !isTornDown else { return }
        isTornDown = true
        overlays.hideAll()
        for popup in Array(popups.values) { popup.close() }
        tabManager.closeAllPages()
        for profile in tabManager.engineProfiles.values { engine.discardProfile(id: profile.id) }
        tabManager.favicons.stop()
        registry.tearDown()
        store.discard()
    }
}
