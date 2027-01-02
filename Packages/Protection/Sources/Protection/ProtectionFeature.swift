import AppShell
import EngineKit
import SwiftUI

/// Ad and tracker blocking (adblock-rust with EasyList and EasyPrivacy), the
/// URL bar's site controls and shield, and the Content Blocking settings.
///
/// Also Chrome extensions: the Extensions settings card installs them from the
/// Chrome Web Store, and `ExtensionLibrary` hands them to Chromium at the next
/// launch. On a Web Store detail page the URL bar shows an "Add to Keystone"
/// button, since the store's own "Add to Chrome" stays disabled in Keystone.
/// Toolbar buttons open declared Manifest V3 popup pages. See
/// docs/ENGINE_SPIKE.md and docs/phases/14-protection.md.
///
/// Also remote control: Settings › Remote Control opens Chromium's DevTools
/// port so Claude Code can drive Keystone, and a URL bar badge shows while it is
/// open. See docs/claude-code.md and docs/phases/claude-devtools.md.
@MainActor
public struct ProtectionFeature: KeystoneFeature {
    public static let id = "protection"

    private let listsDirectory: URL?
    private let fetch: (@Sendable (URL) async throws -> Data)?
    private let dataDirectory: URL?

    /// The request filter covers the whole engine, so there is one controller for every shell
    /// this feature is installed in.
    private final class Shared {
        var controller: ProtectionController?
    }
    private let shared = Shared()

    /// `dataDirectory` is where extensions are kept; without it there is no
    /// Extensions command or settings card.
    public init(dataDirectory: URL? = nil) {
        listsDirectory = nil
        fetch = nil
        self.dataDirectory = dataDirectory
    }

    /// For tests: where lists are cached and how they are downloaded.
    init(listsDirectory: URL, fetch: @escaping @Sendable (URL) async throws -> Data) {
        self.listsDirectory = listsDirectory
        self.fetch = fetch
        dataDirectory = nil
    }

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        if shell.isIncognito {
            if let controller = shared.controller { Self.installIncognito(controller, shell: shell) }
            return
        }
        let lists = FilterLists(directory: listsDirectory ?? FilterLists.defaultDirectory, fetch: fetch)
        let controller = ProtectionController(tabs: shell.tabManager, lists: lists)
        shared.controller = controller
        Self.install(controller, shell: shell)
        if let dataDirectory {
            let library = ExtensionLibrary(dataDirectory: dataDirectory)
            let package = ExtensionPackage(library: library, engineDescription: shell.engine.versionDescription)
            Self.installExtensions(ExtensionsController(library: library, package: package), shell: shell)
            // main.swift read the same file just before starting the engine.
            let store = RemoteControlStore(dataDirectory: dataDirectory)
            Self.installRemoteControl(RemoteControlController(store: store, runningPort: store.load().launchPort),
                                      shell: shell)
        }
    }

    static func installRemoteControl(_ remoteControl: RemoteControlController, shell: Shell) {
        let registry = shell.registry
        registry.commands.register(Command(id: "remoteControl.show", title: "Remote Control…",
                                           keywords: ["claude", "claude code", "devtools", "mcp", "automation"]) { [weak shell] in
            shell?.showSettings(pane: "remoteControl")
        })
        registry.settingsPanes.register(SettingsSection(id: "remoteControl", tab: .advanced, title: "Remote Control",
                                                        icon: "dot.radiowaves.left.and.right", order: 40,
                                                        footer: RemoteControlSettingsView.footer) {
            RemoteControlSettingsView(controller: remoteControl)
        })
        registry.settingsPanes.register(SettingsSection(id: "remoteControl.setup", tab: .advanced,
                                                        title: "Set Up Claude Code", icon: "terminal", order: 41,
                                                        footer: RemoteControlSetupView.footer) {
            RemoteControlSetupView(controller: remoteControl)
        })
        registry.urlBarAccessories.register(URLBarAccessory(id: "protection.remoteControl", placement: .trailing,
                                                            order: 90) { [weak shell] in
            RemoteControlBadge(controller: remoteControl) { shell?.showSettings(pane: "remoteControl") }
        })
    }

    static func installExtensions(_ extensions: ExtensionsController, shell: Shell) {
        let registry = shell.registry
        registry.commands.register(Command(id: "extensions.show", title: "Extensions…",
                                           keywords: ["chrome", "add-ons", "plugins", "web store"],
                                           menu: .app) { [weak shell] in
            shell?.showSettings(pane: "extensions")
        })
        registry.settingsPanes.register(SettingsSection(id: "extensions", tab: .advanced, title: "Extensions",
                                                        icon: "puzzlepiece.extension", order: 30,
                                                        footer: ExtensionsSettingsView.footer) { [weak shell] in
            ExtensionsSettingsView(controller: extensions, browseWebStore: {
                guard let shell else { return }
                Task { await shell.tabManager.openTab(ExtensionPackage.webStoreURL) }
                shell.windowController?.window?.makeKeyAndOrderFront(nil)
            }, openRemoteControl: { shell?.showSettings(pane: "remoteControl") })
        })
        let tabs = shell.tabManager
        let popup = ExtensionPopupController(shell: shell)
        registry.keepAlive(popup)
        registry.urlBarAccessories.register(URLBarAccessory(id: "protection.extensionActions", placement: .trailing,
                                                            order: 70) {
            ExtensionToolbar(controller: extensions, popup: popup)
        })
        registry.urlBarAccessories.register(URLBarAccessory(id: "protection.webStore", placement: .trailing,
                                                            order: 80) { [weak shell] in
            WebStoreButton(controller: extensions, tabs: tabs) { shell?.showSettings(pane: "extensions") }
        })
    }

    @discardableResult
    static func install(_ controller: ProtectionController, shell: Shell) -> Task<Void, Never> {
        let registry = shell.registry
        installSiteControls(controller, shell: shell)
        registry.settingsPanes.register(SettingsSection(id: "protection", tab: .general, title: "Content Blocking",
                                                        icon: "shield.lefthalf.filled", order: 10) {
            ProtectionSettingsView(protection: controller)
        })
        registry.settingsPanes.register(SettingsSection(id: "protection.allowlist", tab: .general,
                                                        title: "Sites Where Blocking Is Off", icon: "shield.slash",
                                                        order: 11) {
            AllowlistSettingsView(protection: controller)
        })
        return Task { await controller.start(engine: shell.engine) }
    }

    /// An incognito session shares the normal one's running controller until it ends.
    static func installIncognito(_ controller: ProtectionController, shell: Shell) {
        controller.incognitoTabs = shell.tabManager
        installSiteControls(controller, shell: shell)
        shell.registry.onTearDown { [weak controller] in controller?.endIncognito() }
    }

    /// The URL bar's controls, the toggle command and the cosmetic filters of one shell's tabs.
    private static func installSiteControls(_ controller: ProtectionController, shell: Shell) {
        let registry = shell.registry
        let tabs = shell.tabManager
        let commands = registry.commands
        registry.urlBarAccessories.register(URLBarAccessory(id: "protection.siteControls", placement: .leading) {
            SiteControlsButton(protection: controller, tabs: tabs, commands: commands)
        })
        registry.urlBarAccessories.register(URLBarAccessory(id: "protection.shield", placement: .trailing) {
            ShieldBadge(protection: controller, tabs: tabs, commands: commands)
        })
        let isIncognito = tabs.isIncognito
        registry.commands.register(Command(id: "protection.toggleSite", title: "Toggle Ad Blocking for This Site",
                                           keywords: ["adblock", "shield", "trackers"], menu: .view, menuGroup: 7,
                                           isEnabled: {
            guard let site = ContentBlocker.site(of: tabs.activeTab?.state.url) else { return false }
            return controller.canSetBlocking(for: site, incognito: isIncognito)
        }, action: {
            guard let site = ContentBlocker.site(of: tabs.activeTab?.state.url) else { return }
            Task { await controller.setBlocking(!controller.isBlocking(site: site), for: site, incognito: isIncognito) }
        }))
        observe(controller, tabs: tabs)
    }

    private static func observe(_ controller: ProtectionController, tabs: TabManager) {
        withObservationTracking {
            _ = tabs.tabStates
        } onChange: { [weak controller, weak tabs] in
            Task { @MainActor in
                guard let controller, let tabs else { return }
                await controller.tabStatesChanged()
                observe(controller, tabs: tabs)
            }
        }
    }
}
