import AppShell
import BrowserCore
import EngineKit
import Foundation

/// Owns content blocking for the running app: the request filter, filter lists,
/// settings, cosmetic filtering and the per-page blocked count.
@MainActor
@Observable
public final class ProtectionController {
    static let enabledKey = "protection.enabled"
    static let allowlistKey = "protection.allowlist"

    public private(set) var isEnabled = true
    public private(set) var allowlist: Set<String> = []
    public private(set) var status = FilterLists.Status()
    public private(set) var isUpdating = false
    /// Bumped whenever blocked counts may have changed (observed by the shield).
    public private(set) var countsVersion = 0

    @ObservationIgnored public let blocker: ContentBlocker
    @ObservationIgnored let lists: FilterLists
    @ObservationIgnored let tabs: TabManager
    @ObservationIgnored private var cosmetics: [SidebarItemID: CosmeticState] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    struct CosmeticState {
        var url: URL
        var key: CSSKey?
        var genericKey: CSSKey?
        var genericDone = false
    }

    init(tabs: TabManager, lists: FilterLists) {
        self.tabs = tabs
        self.lists = lists
        var bump: (@MainActor @Sendable () -> Void)?
        blocker = ContentBlocker { bump?() }
        bump = { [weak self] in self?.countsVersion += 1 }
    }

    // MARK: Lifecycle

    func start(engine: any Engine) async {
        isEnabled = (try? await tabs.store.setting(Self.enabledKey, as: Bool.self)) ?? true
        allowlist = Set((try? await tabs.store.setting(Self.allowlistKey, as: [String].self)) ?? [])
        blocker.isEnabled = isEnabled
        blocker.allowlist = allowlist
        engine.requestFilter = blocker
        if let loaded = await lists.load() { blocker.engine = loaded }
        status = await lists.status
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshIfStale()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
    }

    func refreshIfStale() async {
        if let fresh = await lists.refreshIfStale() { blocker.engine = fresh }
        status = await lists.status
    }

    public func updateNow() async {
        isUpdating = true
        defer { isUpdating = false }
        if let fresh = await lists.refresh() { blocker.engine = fresh }
        status = await lists.status
    }

    // MARK: Settings

    public func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        blocker.isEnabled = enabled
        try? await tabs.store.setSetting(Self.enabledKey, to: enabled)
        tabs.activeTab?.reload()
    }

    public func isBlocking(site: String?) -> Bool {
        isEnabled && !(site.map(allowlist.contains) ?? false)
    }

    /// Turns blocking off (or back on) for one site and reloads the page.
    public func setBlocking(_ blocking: Bool, for site: String) async {
        if blocking { allowlist.remove(site) } else { allowlist.insert(site) }
        blocker.allowlist = allowlist
        try? await tabs.store.setSetting(Self.allowlistKey, to: allowlist.sorted())
        for (id, state) in tabs.tabStates where ContentBlocker.site(of: state.url) == site {
            tabs.liveTab(for: id)?.reload()
        }
    }

    public func blockedCount(for tab: (any EngineTab)?) -> Int {
        _ = countsVersion
        guard let tab else { return 0 }
        return blocker.blockedCount(for: tab.id)
    }

    // MARK: Cosmetic filtering

    /// Hides ad containers: site-specific selectors as soon as a page's URL is
    /// known, generic class/id selectors once it has loaded.
    func tabStatesChanged() async {
        for (id, state) in tabs.tabStates {
            guard let tab = tabs.liveTab(for: id), let url = state.url,
                  ["http", "https"].contains(url.scheme ?? "") else { continue }
            var current = cosmetics[id]
            if current?.url != url {
                if let key = current?.key { await tab.removeCSS(key) }
                if let key = current?.genericKey { await tab.removeCSS(key) }
                current = CosmeticState(url: url)
                cosmetics[id] = current
                await applySpecific(to: tab, id: id, url: url)
            }
            if !state.isLoading, cosmetics[id]?.genericDone == false {
                cosmetics[id]?.genericDone = true
                await applyGeneric(to: tab, id: id, url: url)
            }
        }
        let live = Set(tabs.tabStates.keys)
        cosmetics = cosmetics.filter { live.contains($0.key) }
    }

    private func applySpecific(to tab: any EngineTab, id: SidebarItemID, url: URL) async {
        guard isBlocking(site: ContentBlocker.site(of: url)), let engine = blocker.engine else { return }
        let resources = engine.cosmetics(for: url.absoluteString)
        guard let css = Self.css(hiding: resources.hide) else { return }
        let key = try? await tab.insertCSS(css)
        if cosmetics[id]?.url == url { cosmetics[id]?.key = key }
    }

    private func applyGeneric(to tab: any EngineTab, id: SidebarItemID, url: URL) async {
        guard isBlocking(site: ContentBlocker.site(of: url)), let engine = blocker.engine else { return }
        let resources = engine.cosmetics(for: url.absoluteString)
        guard !resources.generichide,
              let result = try? await tab.executeJavaScript(Self.classesAndIDsScript, userGesture: false) as? [String: Any]
        else { return }
        let classes = result["classes"] as? [String] ?? []
        let ids = result["ids"] as? [String] ?? []
        let selectors = engine.hiddenSelectors(classes: classes, ids: ids, exceptions: resources.exceptions)
        guard let css = Self.css(hiding: selectors) else { return }
        let key = try? await tab.insertCSS(css)
        if cosmetics[id]?.url == url { cosmetics[id]?.genericKey = key }
    }

    nonisolated static func css(hiding selectors: [String]) -> String? {
        guard !selectors.isEmpty else { return nil }
        // One rule per chunk: an invalid selector only drops its own chunk.
        return stride(from: 0, to: selectors.count, by: 50).map { start in
            selectors[start..<min(start + 50, selectors.count)].joined(separator: ",\n")
                + " { display: none !important; }"
        }.joined(separator: "\n")
    }

    /// Collects the page's class names and ids (capped) for generic hiding.
    static let classesAndIDsScript = """
    (() => {
      const classes = new Set(), ids = new Set();
      for (const el of document.querySelectorAll('[class],[id]')) {
        if (el.id) ids.add(el.id);
        for (const c of el.classList) classes.add(c);
        if (classes.size > 5000) break;
      }
      return { classes: [...classes], ids: [...ids] };
    })()
    """

    // MARK: Site actions

    /// Deletes the site's cookies, then reloads.
    public func clearCookiesAndReload(_ tab: any EngineTab) async -> Int {
        guard let url = tab.state.url else { return 0 }
        let removed = await tab.profile.cookies.deleteCookies(for: url, named: nil)
        tab.reload()
        return removed
    }
}
