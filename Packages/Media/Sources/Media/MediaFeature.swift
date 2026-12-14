import AppShell
import EngineKit
import SwiftUI

/// Picture in Picture, the sidebar media card with Now Playing and media keys,
/// and developer mode for local sites.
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
    let devToolbar: DevToolbarModel
    let nowPlaying: NowPlayingBridge

    init(tabs: TabManager, overlays: OverlayHost?, nowPlaying publisher: NowPlayingPublisher) {
        self.tabs = tabs
        center = MediaCenter(tabs: tabs)
        pip = AutoPictureInPicture(tabs: tabs)
        devToolbar = DevToolbarModel(tabs: tabs, overlays: overlays)
        nowPlaying = NowPlayingBridge(media: center, publisher: publisher)
        center.onChange = { [weak nowPlaying] in nowPlaying?.update() }
    }

    func install(in registry: FeatureRegistry) {
        registry.keepAlive(self)
        let hooks = tabs.eventHooks
        hooks.mediaSessionChanged = { [center] tab, session in center.sessionChanged(tab, session) }
        hooks.consoleMessage = { [devToolbar] tab, message in devToolbar.consoleMessage(tab, message) }
        hooks.tabClosed = { [center] tab in center.tabClosed(tab) }

        let center = center
        registry.sidebarSections.register(SidebarSection(id: "media.card", placement: .bottom, order: 90) {
            MediaCard(media: center)
        })
        let pip = pip
        let devToolbar = devToolbar
        registry.settingsPanes.register(SettingsPane(id: "media", title: "Media", icon: "play.rectangle", order: 40) {
            MediaSettingsView(pip: pip, devToolbar: devToolbar)
        })
        registerCommands(in: registry)
        observe()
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

    func tabsChanged() async {
        center.refresh()
        devToolbar.update()
        await pip.activeTabChanged()
    }
}
