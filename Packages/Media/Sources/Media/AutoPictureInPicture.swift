import AppShell
import BrowserCore
import EngineKit
import Foundation

/// Arc's automatic picture-in-picture: leaving a tab whose video is playing
/// (with sound) pops it out; coming back puts it back.
@MainActor
@Observable
final class AutoPictureInPicture {
    static let enabledKey = "media.autoPiP"
    static let exceptionsKey = "media.autoPiPExceptions"

    private(set) var isEnabled = true
    /// Sites (host without www.) where it never happens.
    private(set) var exceptions: Set<String> = []
    @ObservationIgnored private let tabs: TabManager
    @ObservationIgnored private var lastActive: SidebarItemID?
    /// Tabs we popped out, to put back when they are shown again.
    @ObservationIgnored private(set) var poppedOut: Set<SidebarItemID> = []
    /// Enters (true) or leaves (false) picture-in-picture. Replaced in tests.
    @ObservationIgnored var setPictureInPicture: @MainActor (any EngineTab, Bool) async -> Bool = { tab, enter in
        if enter {
            return (try? await tab.requestPictureInPicture()) != nil
        }
        _ = try? await tab.executeJavaScript(AutoPictureInPicture.exitScript, userGesture: true)
        return true
    }

    static let exitScript = "document.pictureInPictureElement ? document.exitPictureInPicture().then(() => true) : false"

    init(tabs: TabManager) {
        self.tabs = tabs
        lastActive = tabs.activeItemID
    }

    func load() async {
        isEnabled = (try? await tabs.store.setting(Self.enabledKey, as: Bool.self)) ?? true
        exceptions = Set((try? await tabs.store.setting(Self.exceptionsKey, as: [String].self)) ?? [])
    }

    func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        try? await tabs.store.setSetting(Self.enabledKey, to: enabled)
    }

    func setException(_ excluded: Bool, for site: String) async {
        if excluded { exceptions.insert(site) } else { exceptions.remove(site) }
        try? await tabs.store.setSetting(Self.exceptionsKey, to: exceptions.sorted())
    }

    static func site(of url: URL?) -> String? {
        guard let host = url?.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Whether leaving this tab should pop its video out.
    func qualifies(_ state: TabState) -> Bool {
        guard isEnabled, state.hasVideoPlaying, state.isAudible, !state.isMuted else { return false }
        return !(Self.site(of: state.url).map(exceptions.contains) ?? false)
    }

    /// Call when the active tab changes.
    func activeTabChanged() async {
        let current = tabs.activeItemID
        guard current != lastActive else { return }
        let previous = lastActive
        lastActive = current
        if let current, poppedOut.remove(current) != nil, let tab = tabs.liveTab(for: current) {
            _ = await setPictureInPicture(tab, false)
        }
        if let previous, let tab = tabs.liveTab(for: previous), qualifies(tab.state) {
            if await setPictureInPicture(tab, true) { poppedOut.insert(previous) }
        }
    }

    /// Manual toggle for the active tab.
    func toggleActive() async {
        guard let id = tabs.activeItemID, let tab = tabs.liveTab(for: id) else { return }
        _ = try? await tab.requestPictureInPicture()
    }
}
