import AppKit
import AppShell
import BrowserCore
import EngineKit
import SwiftUI

/// Picture in Picture, the sidebar media card with Now Playing and media keys,
/// developer mode for local sites, and a way out for pages whose media needs DRM.
@MainActor
public struct MediaFeature: KeystoneFeature {
    public static let id = "media"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        let media = MediaComponents(tabs: shell.tabManager, overlays: shell.overlays, nowPlaying: SystemNowPlaying())
        media.install(in: registry)
    }
}

/// Everything the feature owns for one shell; kept alive by the closures it installs.
@MainActor
final class MediaComponents {
    let tabs: TabManager
    let center: MediaCenter
    let pip: AutoPictureInPicture
    let pipCorners = PictureInPictureCorners()
    let pipShape = PictureInPictureShape()
    let pipTitleMask: PictureInPictureTitleMask
    let pipTitle: PictureInPictureTitle
    let pipLiveSeek: PictureInPictureLiveSeek
    let devToolbar: DevToolbarModel
    let protectedMedia: ProtectedMediaModel
    let nowPlaying: NowPlayingBridge
    private var appObservers: [any NSObjectProtocol] = []

    init(tabs: TabManager, overlays: OverlayHost?, nowPlaying publisher: NowPlayingPublisher) {
        self.tabs = tabs
        center = MediaCenter(tabs: tabs)
        pip = AutoPictureInPicture(tabs: tabs)
        let titleMask = PictureInPictureTitleMask()
        pipTitleMask = titleMask
        pipTitle = PictureInPictureTitle(tabs: tabs, center: center, pip: pip, titleMask: titleMask)
        pipLiveSeek = PictureInPictureLiveSeek(tabs: tabs, title: pipTitle, titleMask: titleMask)
        devToolbar = DevToolbarModel(tabs: tabs, overlays: overlays)
        protectedMedia = ProtectedMediaModel(tabs: tabs)
        nowPlaying = NowPlayingBridge(media: center, publisher: publisher)
        center.onChange = { [weak nowPlaying] in nowPlaying?.update() }
    }

    func install(in registry: FeatureRegistry) {
        registry.keepAlive(self)
        let hooks = tabs.eventHooks
        hooks.mediaSessionChanged = { [center] tab, session in center.sessionChanged(tab, session) }
        hooks.consoleMessage = { [devToolbar, protectedMedia] tab, message in
            devToolbar.consoleMessage(tab, message)
            protectedMedia.consoleMessage(tab, message)
        }
        hooks.tabClosed = { [center, protectedMedia] tab in
            center.tabClosed(tab)
            protectedMedia.tabClosed(tab)
        }
        hooks.activationRequested = { [weak self, weak shell = registry.shell] tab in
            Task { await self?.returnToTab(tab, shell: shell) }
        }

        let center = center
        // keepAlive above holds self; weak avoids a cycle through the registry.
        registry.sidebarSections.register(SidebarSection(id: "media.card", placement: .bottom, order: 90) { [weak self] in
            MediaCard(media: center, onClose: { id in Task { await self?.close(id) } })
        })
        let protectedMedia = protectedMedia
        registry.urlBarAccessories.register(URLBarAccessory(id: "media.protectedMedia", placement: .trailing, order: 85) {
            ProtectedMediaButton(model: protectedMedia)
        })
        let pip = pip
        let devToolbar = devToolbar
        registry.settingsPanes.register(SettingsSection(id: "media", tab: .advanced, title: "Picture in Picture", icon: "pip",
                                                        order: 20) {
            PictureInPictureSettingsView(pip: pip)
        })
        registry.settingsPanes.register(SettingsSection(id: "developer", tab: .advanced, title: "Developer", icon: "hammer",
                                                        order: 50) {
            DeveloperSettingsView(devToolbar: devToolbar)
        })
        registerCommands(in: registry)
        observe()
        observeApp(shell: registry.shell)
        pipCorners.start()
        pipShape.start()
        // Before pipTitle, so the video name attaches after (above) the band that hides Chromium's title.
        pipTitleMask.start()
        pipTitle.onOpen = { [weak self, weak shell = registry.shell] id in
            Task { await self?.openFromPictureInPicture(id, shell: shell) }
        }
        pipTitle.start()
        pipLiveSeek.start()
        Task {
            await pip.load()
            await devToolbar.load()
            devToolbar.update()
        }
    }

    private func registerCommands(in registry: FeatureRegistry) {
        let tabs = tabs
        let pip = pip
        let center = center
        let protectedMedia = protectedMedia
        registry.commands.register(Command(id: "media.pictureInPicture", title: "Picture in Picture",
                                           keywords: ["pip", "pop out", "video"], menu: .view, menuGroup: 8,
                                           isEnabled: { tabs.activeTab?.state.hasVideoPlaying == true },
                                           action: { Task { await pip.toggleActive() } }))
        registry.commands.register(Command(id: "media.autoPiPSite", title: "Turn Off Auto Picture in Picture for This Site",
                                           keywords: ["pip", "exception"],
                                           isEnabled: { AutoPictureInPicture.site(of: tabs.activeTab?.state.url) != nil },
                                           action: {
            guard let site = AutoPictureInPicture.site(of: tabs.activeTab?.state.url) else { return }
            Task { await pip.setException(!pip.exceptions.contains(site), for: site) }
        }))
        registry.commands.register(Command(id: "media.playPause", title: "Play / Pause Media",
                                           keywords: ["music", "pause", "resume"],
                                           isEnabled: { center.current != nil },
                                           action: { if let id = center.current?.id { Task { await center.togglePlay(id) } } }))
        registry.commands.register(Command(id: "media.openInSafari", title: "Open Page in Safari",
                                           keywords: ["drm", "widevine", "netflix", "protected", "other browser"],
                                           isEnabled: { protectedMedia.activeURLNeedsFallback != nil
                                               && !protectedMedia.installedBrowsers().isEmpty },
                                           action: { Task { await protectedMedia.openActiveInPrimary() } }))
    }

    private func observe() {
        withObservationTracking {
            _ = tabs.activeItemID
            _ = tabs.tabStates
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.tabsChanged()
                self.observe()
            }
        }
    }

    /// Pops the playing video out when another app takes over, and puts it back when the
    /// browser window is used again. Waiting for the window, not just the app, keeps the
    /// video out while the user clicks its floating window (which belongs to Keystone too).
    private func observeApp(shell: Shell?) {
        let center = NotificationCenter.default
        appObservers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [pip] _ in
                Task { @MainActor in await pip.leftBrowser() }
            },
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [pip, weak shell] _ in
                Task { @MainActor in
                    guard let main = shell?.windowController?.window, let key = NSApp.keyWindow,
                          key === main || key.parent === main else { return }
                    await pip.returnedToBrowser()
                }
            },
        ]
    }

    /// Shows the tab whose picture-in-picture window asked to go back to it.
    func returnToTab(_ tab: any EngineTab, shell: Shell?) async {
        guard let id = tabs.sidebarItemID(for: tab) else {
            bringForward(tab.view.window) // Quick Window, Peek or a popup
            return
        }
        pip.didLeave(id)
        // Before raising the window, so it never shows the wrong tab first.
        await center.goTo(id)
        bringForward(shell?.windowController?.window)
    }

    /// The card's close button: takes the video out of picture-in-picture, stops it, hides the card.
    func close(_ id: SidebarItemID) async {
        await pip.exit(id)
        await center.dismiss(id)
    }

    /// The video title on the floating window was clicked: end picture-in-picture and show its tab.
    func openFromPictureInPicture(_ id: SidebarItemID, shell: Shell?) async {
        guard let tab = tabs.liveTab(for: id) else { return }
        _ = try? await tab.executeJavaScript(AutoPictureInPicture.exitScript, userGesture: true)
        await returnToTab(tab, shell: shell)
    }

    private func bringForward(_ window: NSWindow?) {
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        (NSApp as NSApplication?)?.activate()
    }

    func tabsChanged() async {
        center.refresh()
        devToolbar.update()
        protectedMedia.update()
        await pip.activeTabChanged()
    }
}
