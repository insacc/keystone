import AppShell
import BrowserCore
import EngineKit
import Foundation

/// Arc's automatic picture-in-picture: leaving a tab whose video is playing
/// (with sound), for another tab or another app, pops it out; coming back puts it back.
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
    /// Whether the browser window is in use, rather than another app.
    @ObservationIgnored private var isBrowserInUse = true
    /// Enters (true) or leaves (false) picture-in-picture; false when nothing changed. Replaced in tests.
    @ObservationIgnored var setPictureInPicture: @MainActor (any EngineTab, Bool) async -> Bool = { tab, enter in
        if enter {
            // The engine call toggles: leave a video the user already popped out alone.
            let isOut = try? await tab.executeJavaScript("!!document.pictureInPictureElement") as? Bool
            if isOut == true { return false }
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
        if let current { await putBack(current) }
        // Focusing another window leaves the tab on screen in its own.
        if let previous, !isShownInAnotherWindow(previous) { await popOut(previous) }
    }

    private func isShownInAnotherWindow(_ id: SidebarItemID) -> Bool {
        tabs.sessions.contains { $0 !== tabs.currentSession && $0.visibleItemIDs.contains(id) }
    }

    /// Call when another app takes over from Keystone.
    func leftBrowser() async {
        guard isBrowserInUse else { return }
        isBrowserInUse = false
        if let active = tabs.activeItemID { await popOut(active) }
    }

    /// Call when the browser window is in use again.
    func returnedToBrowser() async {
        guard !isBrowserInUse else { return }
        isBrowserInUse = true
        if let active = tabs.activeItemID { await putBack(active) }
    }

    /// Call when the user ended picture-in-picture from its own window.
    func didLeave(_ id: SidebarItemID) {
        poppedOut.remove(id)
    }

    /// Ends picture-in-picture for a tab the user closed from the sidebar, whether it was
    /// popped out automatically or by hand.
    func exit(_ id: SidebarItemID) async {
        poppedOut.remove(id)
        guard let tab = tabs.liveTab(for: id) else { return }
        _ = await setPictureInPicture(tab, false)
    }

    private func popOut(_ id: SidebarItemID) async {
        guard !poppedOut.contains(id), let tab = tabs.liveTab(for: id), qualifies(tab.state),
              await setPictureInPicture(tab, true) else { return }
        poppedOut.insert(id)
        // The user may have come back while the page was popping it out.
        if isBrowserInUse, tabs.activeItemID == id { await putBack(id) }
    }

    private func putBack(_ id: SidebarItemID) async {
        guard poppedOut.remove(id) != nil, let tab = tabs.liveTab(for: id) else { return }
        _ = await setPictureInPicture(tab, false)
    }

    /// Manual toggle for the active tab.
    func toggleActive() async {
        guard let id = tabs.activeItemID, let tab = tabs.liveTab(for: id) else { return }
        _ = try? await tab.requestPictureInPicture()
    }
}
