import AppKit
import AppShell
import BrowserCore
import EngineKit

/// What one tab is playing.
public struct MediaEntry: Equatable, Identifiable, Sendable {
    public var id: SidebarItemID
    public var tabID: TabID
    public var title: String
    public var artist: String
    public var artworkURL: URL?
    public var faviconData: Data?
    public var pageTitle: String
    public var isPlaying: Bool
    public var isAudible: Bool
    public var isMuted: Bool
    public var hasVideo: Bool
    /// When it last started playing (most recent wins the card and Now Playing).
    public var startedAt: Date

    public var displayTitle: String { title.isEmpty ? pageTitle : title }
}

/// Media across every tab in every space, fed by tab state (audible, video
/// playing, muted) and media session events. Drives the sidebar card and Now Playing.
@MainActor
@Observable
public final class MediaCenter {
    public private(set) var entries: [SidebarItemID: MediaEntry] = [:]
    @ObservationIgnored private var sessions: [SidebarItemID: MediaSessionInfo] = [:]
    /// Site each entry was playing on.
    @ObservationIgnored private var hosts: [SidebarItemID: String?] = [:]
    @ObservationIgnored let tabs: TabManager
    @ObservationIgnored var now: () -> Date = Date.init
    /// Called after entries change (Now Playing listens).
    @ObservationIgnored var onChange: (() -> Void)?

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    /// The entry the card and Now Playing show: playing first, then most recent.
    public var current: MediaEntry? {
        entries.values.max { lhs, rhs in
            if lhs.isPlaying != rhs.isPlaying { return !lhs.isPlaying }
            return lhs.startedAt < rhs.startedAt
        }
    }

    func itemID(of tab: any EngineTab) -> SidebarItemID? {
        tabs.tabStates.keys.first { tabs.liveTab(for: $0) === tab }
    }

    // MARK: Inputs

    func sessionChanged(_ tab: any EngineTab, _ session: MediaSessionInfo?) {
        guard let id = itemID(of: tab) else { return }
        sessions[id] = session
        refresh()
    }

    func tabClosed(_ tab: any EngineTab) {
        guard let id = entries.first(where: { $0.value.tabID == tab.id })?.key else { return }
        sessions[id] = nil
        entries[id] = nil
        onChange?()
    }

    /// Rebuilds entries from tab states; call when `tabStates` changes.
    func refresh() {
        var next: [SidebarItemID: MediaEntry] = [:]
        for (id, state) in tabs.tabStates {
            guard let tab = tabs.liveTab(for: id) else { continue }
            let session = sessions[id]
            let playing = session?.isPlaying ?? (state.isAudible || state.hasVideoPlaying)
            // A paused tab stays on the card while it is on the same site; it leaves when it
            // closes or navigates elsewhere.
            let host = state.url?.host()
            let previous = entries[id].flatMap { hosts[id] == host ? $0 : nil }
            guard playing || session != nil || previous != nil else { continue }
            hosts[id] = host
            let startedAt = playing && !(previous?.isPlaying ?? false) ? now() : (previous?.startedAt ?? now())
            next[id] = MediaEntry(id: id, tabID: tab.id, title: session?.title ?? "", artist: session?.artist ?? "",
                                  artworkURL: session?.artworkURL, faviconData: state.faviconData,
                                  pageTitle: state.title, isPlaying: playing, isAudible: state.isAudible,
                                  isMuted: state.isMuted, hasVideo: state.hasVideoPlaying, startedAt: startedAt)
        }
        sessions = sessions.filter { next[$0.key] != nil }
        hosts = hosts.filter { next[$0.key] != nil }
        if next != entries {
            entries = next
            onChange?()
        }
    }

    // MARK: Actions

    public func play(_ id: SidebarItemID) async { await run(Self.playScript, in: id) }
    public func pause(_ id: SidebarItemID) async { await run(Self.pauseScript, in: id) }

    public func togglePlay(_ id: SidebarItemID) async {
        guard let entry = entries[id] else { return }
        if entry.isPlaying { await pause(id) } else { await play(id) }
    }

    public func toggleMute(_ id: SidebarItemID) {
        guard let tab = tabs.liveTab(for: id) else { return }
        tab.setMuted(!tab.state.isMuted)
    }

    /// Shows the tab, switching space if needed.
    public func goTo(_ id: SidebarItemID) async {
        await tabs.activate(id)
        if tabs.activeItemID != id { await tabs.activate(id) }
    }

    /// Stops a tab's media and removes it from the card.
    public func dismiss(_ id: SidebarItemID) async {
        await pause(id)
        entries[id] = nil
        sessions[id] = nil
        onChange?()
    }

    private func run(_ script: String, in id: SidebarItemID) async {
        guard let tab = tabs.liveTab(for: id) else { return }
        _ = try? await tab.executeJavaScript(script, userGesture: true)
        if var session = sessions[id] {
            session.isPlaying = script == Self.playScript
            sessions[id] = session
        }
        refresh()
    }

    /// The page's main media element: the largest playing one, else the largest.
    static let mainMediaExpression = """
    [...document.querySelectorAll('video, audio')]
      .sort((a, b) => (!a.paused - !b.paused) * -1e9 + (b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight))[0]
    """
    static let playScript = "(() => { const m = \(mainMediaExpression); if (m) m.play(); return !!m; })()"
    static let pauseScript = "(() => { for (const m of document.querySelectorAll('video, audio')) m.pause(); return true; })()"
}
