import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import SwiftUI

/// Browser essentials: find, zoom, downloads, page context menus, permission
/// prompts, full screen, print, file opening, settings and Arc's shortcuts.
@MainActor
public struct EssentialsFeature: KeystoneFeature {
    public static let id = "essentials"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        let essentials = Essentials(shell: shell)
        essentials.install()
    }
}

/// Owns the feature's state for one shell; kept alive by the closures it installs.
@MainActor
final class Essentials {
    private(set) weak var shell: Shell?
    let tabs: TabManager
    let registry: FeatureRegistry
    let toaster: Toaster
    let find: FindModel
    let zoom: ZoomController
    let downloads: DownloadsModel
    let permissions: PermissionsController
    let switcher: TabSwitcher
    let shortcutsEditor: ShortcutsEditor
    var contextMenu: PageContextMenu
    /// The sidebar was visible before a page went full screen.
    private var fullscreen: (enteredWindowFullScreen: Bool, sidebarWasHidden: Bool)?

    init(shell: Shell) {
        self.shell = shell
        tabs = shell.tabManager
        registry = shell.registry
        toaster = Toaster(overlays: shell.overlays)
        downloads = DownloadsModel(savesSources: !shell.isIncognito)
        find = FindModel { [weak tabs = shell.tabManager] in tabs?.activeTab }
        zoom = ZoomController(tabs: shell.tabManager, toaster: toaster)
        permissions = PermissionsController(store: shell.store, overlays: shell.overlays)
        switcher = TabSwitcher(tabs: shell.tabManager)
        shortcutsEditor = ShortcutsEditor(commands: registry.commands, shortcuts: registry.shortcuts, store: shell.store)
        contextMenu = PageContextMenu(tabs: shell.tabManager, toaster: toaster)
    }

    func install() {
        registry.keepAlive(self)
        registry.onTearDown { [fetches = contextMenu.fetches] in fetches.end() }
        installHooks()
        registerCommands()
        registerViews()
        observeTabs()
        Task { await loadSettings() }
    }

    private func installHooks() {
        let hooks = tabs.eventHooks
        hooks.contextMenu = { [self] tab, params in contextMenu.menu(for: tab, params: params) }
        hooks.permission = { [self] tab, request in await permissions.decide(tab, request) }
        hooks.downloadDestination = { [self] tab, download in downloads.destination(for: download, from: tab) }
        hooks.downloadUpdated = { [self] _, download in downloads.updated(download) }
        hooks.fullscreenChanged = { [self] tab, isFullscreen in pageFullscreenChanged(tab, isFullscreen) }
        downloads.restart = { [weak tabs] url in
            guard let tabs else { return }
            if let tab = tabs.activeTab { tab.load(url) } else { Task { await tabs.openTab(url) } }
        }
        find.onClose = { [weak overlays = registry.overlays] in overlays?.hide(FindModel.overlayID) }
    }

    private func registerViews() {
        let downloads = downloads
        registry.sidebarSections.register(SidebarSection(id: "essentials.downloads", placement: .bottomBar, order: 50) {
            DownloadsButton(model: downloads)
        })
        registry.library.register(LibrarySection(id: "downloads", title: DownloadsLibraryText.title,
                                                 icon: "arrow.down.circle", order: 10) {
            DownloadsLibraryView(model: downloads)
        })
        registry.settingsPanes.register(SettingsSection(id: "downloads", tab: .profiles, title: "Downloads",
                                                        icon: "arrow.down.circle", order: 30,
                                                        footer: DownloadsSettingsView.footer) { [downloads, tabs] in
            DownloadsSettingsView(model: downloads) { url in
                Task { try? await tabs.store.setSetting(DownloadsModel.folderKey, to: url.path) }
            }
        })
        registry.settingsPanes.register(SettingsSection(id: "permissions", tab: .profiles, title: "Privacy and Security",
                                                        icon: "hand.raised", order: 40) { [permissions] in
            SitePermissionsView(controller: permissions)
        })
        registry.settingsPanes.register(SettingsSection(id: "shortcuts", tab: .shortcuts, title: "Shortcuts",
                                                        icon: "keyboard", order: 0) { [shortcutsEditor] in
            ShortcutsSectionView(editor: shortcutsEditor)
        })
    }

    private func loadSettings() async {
        await shortcutsEditor.load()
        if let path = try? await tabs.store.setting(DownloadsModel.folderKey, as: String.self) {
            downloads.folder = URL(fileURLWithPath: path, isDirectory: true)
        }
        await zoom.load()
        await permissions.load()
    }

    // MARK: Observation

    private func observeTabs() {
        withObservationTracking {
            _ = tabs.activeItemID
            _ = tabs.tabStates
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.tabsChanged()
                self.observeTabs()
            }
        }
    }

    func tabsChanged() {
        switcher.noteActivated(tabs.activeItemID)
        Task { await zoom.tabStatesChanged() }
        if let profile = tabs.activeTab?.profile { Task { await permissions.attach(profile) } }
    }

    // MARK: Find

    func showFind() {
        guard tabs.activeTab != nil else { return }
        let find = find
        registry.overlays.show(FindModel.overlayID, at: .pageTopTrailing(size: FindBarView.size, inset: 10),
                               options: .init(takesFocus: true, dismissOnOutsideClick: false, cornerRadius: CornerRadius.card),
                               onDismiss: { [weak self] in self?.tabs.activeTab?.stopFind(clearSelection: false) },
                               content: { FindBarView(model: find) })
        find.opened()
    }

    // MARK: Full screen

    func pageFullscreenChanged(_ tab: any EngineTab, _ isFullscreen: Bool) {
        guard let controller = shell?.windowController, let window = controller.window else { return }
        let windowIsFullScreen = window.styleMask.contains(.fullScreen)
        if isFullscreen {
            guard fullscreen == nil else { return }
            fullscreen = (!windowIsFullScreen, controller.isSidebarHidden)
            controller.setSidebarHidden(true, animated: false)
            if !windowIsFullScreen { window.toggleFullScreen(nil) }
        } else if let previous = fullscreen {
            fullscreen = nil
            if previous.enteredWindowFullScreen, windowIsFullScreen { window.toggleFullScreen(nil) }
            controller.setSidebarHidden(previous.sidebarWasHidden, animated: false)
        }
    }

    // MARK: Small actions

    func copyURL() {
        guard let url = tabs.activeTab?.state.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        toaster.show("Copied", icon: "link")
    }

    func openFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.html, .pdf, .image, .plainText, .svg, .xml]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK else { return }
        let files = panel.urls
        Task { for file in files { await tabs.openTab(file) } }
    }

    func exportPDF() {
        // REQUEST: docs/requests/09-essentials.md (EngineTab.printToPDF). Until then the
        // print panel's PDF menu does it.
        guard let tab = tabs.activeTab else { return }
        toaster.show("Choose PDF › Save as PDF", icon: "doc.richtext", duration: .seconds(3))
        tab.print()
    }

    func showDownloads() {
        registry.overlays.show("essentials.downloads", at: .pageTopTrailing(size: CGSize(width: 340, height: 300), inset: 10),
                               options: .init(takesFocus: true, dismissOnOutsideClick: true)) { [downloads] in
            DownloadsList(model: downloads).background(.regularMaterial)
        }
    }
}
