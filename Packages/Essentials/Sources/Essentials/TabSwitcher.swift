import AppShell
import BrowserCore
import Foundation

/// Arc's tab shortcuts: ⌘1…8 (nth favorite, then pinned tab), ⌘9 (last tab),
/// ⌃Tab / ⌃⇧Tab (recently used order), ⌘D (pin / unpin).
@MainActor
final class TabSwitcher {
    enum Target: Equatable {
        case favorite(URL)
        case item(SidebarItemID)
    }

    /// Presses closer together than this continue one ⌃Tab walk.
    static let cycleWindow: TimeInterval = 1.2

    private let tabs: TabManager
    var now: () -> Date = Date.init
    /// Most recently used first.
    private(set) var recent: [SidebarItemID] = []
    private var walk: (order: [SidebarItemID], index: Int)?
    private var lastCycle = Date.distantPast

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    private var cycling: Bool { now().timeIntervalSince(lastCycle) < Self.cycleWindow }

    /// Called whenever the active tab changes.
    func noteActivated(_ id: SidebarItemID?) {
        guard let id, !cycling else { return }
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > 100 { recent.removeLast(recent.count - 100) }
    }

    /// ⌃Tab (forward) and ⌃⇧Tab: walk the recently used tabs of this space.
    func cycle(forward: Bool) async {
        if !cycling || walk == nil {
            if let active = tabs.activeItemID {
                recent.removeAll { $0 == active }
                recent.insert(active, at: 0)
            }
            let alive = recent.filter { tabs.item($0)?.kind == .tab }
            walk = (alive, 0)
        }
        lastCycle = now()
        guard var current = walk, current.order.count > 1 else { return }
        let count = current.order.count
        current.index = (current.index + (forward ? 1 : -1) + count) % count
        walk = current
        await tabs.activate(current.order[current.index])
    }

    // MARK: Numbers

    func numberedTargets() async -> [Target] {
        let favorites = (try? await tabs.store.favorites()) ?? []
        let pinned = tabs.contents.flattened.filter { $0.section == .pinned && $0.kind == .tab }
        return favorites.compactMap { URL(string: $0.url).map(Target.favorite) } + pinned.map { .item($0.id) }
    }

    /// ⌘1…⌘8.
    func select(number: Int) async {
        let targets = await numberedTargets()
        guard number >= 1, number <= targets.count else { return }
        await open(targets[number - 1])
    }

    /// ⌘9: the last tab in the sidebar.
    func selectLast() async {
        guard let last = tabs.contents.flattened.last(where: { $0.kind == .tab }) else { return }
        await tabs.activate(last.id)
    }

    private func open(_ target: Target) async {
        switch target {
        case .item(let id):
            await tabs.activate(id)
        case .favorite(let url):
            // A favorite already open in this space is switched to, not opened twice.
            let host = url.host()
            let open = tabs.contents.flattened.first { item in
                guard item.kind == .tab, let current = item.currentURL ?? item.pinnedURL else { return false }
                return URL(string: current)?.host() == host
            }
            if let open {
                await tabs.activate(open.id)
            } else {
                await tabs.openTab(url)
            }
        }
    }

    // MARK: Pinning

    /// ⌘D: pins a Today tab, unpins a pinned one.
    func togglePin() async {
        guard let id = tabs.activeItemID, let item = tabs.item(id) else { return }
        do {
            if item.section == .pinned {
                try await tabs.store.unpin(id)
            } else {
                try await tabs.store.pin(id)
            }
        } catch {
            NSLog("Essentials: pin toggle failed: \(error)")
        }
    }
}
