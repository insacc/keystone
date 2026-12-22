import AppShell
import BrowserCore
import EngineKit
import Foundation
import Observation

/// Air Traffic Control: rules that send links to a space (or a Quick Window).
@MainActor
@Observable
final class RoutingController {
    static let inAppKey = "routing.inApp"
    /// Asked before Quick Window's default (order 1000).
    static let routerOrder = 10

    let tabs: TabManager
    @ObservationIgnored weak var router: ExternalLinkRouter?
    private(set) var rules: [RouteRule] = []
    /// "Also route links clicked inside other spaces" (off by default).
    private(set) var routesInApp = false
    @ObservationIgnored private var task: Task<Void, Never>?

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    var store: BrowserStore { tabs.store }
    var spaceIDs: Set<SpaceID> { Set(tabs.spaces.map(\.id)) }

    func install(router: ExternalLinkRouter) {
        self.router = router
        router.register("air-traffic-control", order: Self.routerOrder) { [weak self] link in self?.destination(for: link.url) }
        tabs.eventHooks.newTab = { [weak self] url, opener, disposition in
            self?.routeNewTab(url, from: opener, disposition: disposition) ?? false
        }
        task = Task { [weak self] in
            guard let store = self?.store else { return }
            self?.routesInApp = (try? await store.setting(Self.inAppKey, as: Bool.self)) ?? false
            do {
                for try await rows in store.observeRoutingRules() {
                    self?.rules = rows.compactMap(RouteRule.decode)
                }
            } catch {
                NSLog("Routing: rules stream ended: \(error)")
            }
        }
    }

    func stop() { task?.cancel() }

    // MARK: Deciding

    func match(_ url: URL) -> RouteRule? {
        RuleMatcher.firstMatch(rules, for: url, spaces: spaceIDs)
    }

    /// Links from other apps: the first matching rule decides; nil falls through.
    func destination(for url: URL) -> ExternalLinkDestination? {
        guard let rule = match(url) else { return nil }
        return rule.openIn == .quickWindow ? .quickWindow : .space(rule.space)
    }

    /// Links clicked inside the browser (when enabled): a rule for another space takes them there.
    func routeNewTab(_ url: URL, from opener: any EngineTab, disposition: NewTabDisposition) -> Bool {
        guard routesInApp, let rule = match(url) else { return false }
        let openerSpace = tabs.sidebarItemID(for: opener).flatMap(tabs.item)?.spaceID ?? tabs.activeSpaceID
        guard rule.space != openerSpace else { return false }
        if rule.openIn == .quickWindow, let present = router?.presentQuickWindow {
            present(ExternalLink(url: url))
            return true
        }
        let tabs = tabs
        Task {
            await tabs.switchToSpace(rule.space, restoringSelection: false)
            await tabs.openTab(url, activate: disposition != .background)
        }
        return true
    }

    // MARK: Editing

    func setRoutesInApp(_ value: Bool) {
        routesInApp = value
        Task { try? await store.setSetting(Self.inAppKey, to: value) }
    }

    @discardableResult
    func add(_ rule: RouteRule) async -> RoutingRuleID? {
        guard let payload = rule.payload else { return nil }
        return try? await store.addRoutingRule(payload).id
    }

    func update(_ rule: RouteRule) async {
        guard let payload = rule.payload else { return }
        try? await store.updateRoutingRule(rule.id, payload: payload)
    }

    func delete(_ id: RoutingRuleID) async {
        try? await store.deleteRoutingRule(id)
    }

    /// Moves rules (list indices, as SwiftUI's onMove gives them).
    func move(from source: IndexSet, to destination: Int) async {
        var order = rules
        order.move(fromOffsets: source, toOffset: destination)
        guard let moved = source.first.map({ rules[$0] }), let index = order.firstIndex(of: moved) else { return }
        let placement: Placement<RoutingRuleID> = index + 1 < order.count ? .before(order[index + 1].id)
            : index > 0 ? .after(order[index - 1].id) : .top
        try? await store.moveRoutingRule(moved.id, to: placement)
    }

    /// "Always open <current domain> in <space>".
    @discardableResult
    func alwaysOpenCurrentSite(in space: SpaceID) async -> RouteRule? {
        guard let host = RouteRule.host(tabs.activeTab?.state.url?.host()) else { return nil }
        if let existing = rules.first(where: { $0.match == .domain && RouteRule.host($0.pattern) == host }) {
            var updated = existing
            updated.space = space
            updated.enabled = true
            await update(updated)
            return updated
        }
        let rule = RouteRule(match: .domain, pattern: host, space: space)
        guard await add(rule) != nil else { return nil }
        return rule
    }
}
