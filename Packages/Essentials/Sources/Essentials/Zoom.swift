import AppShell
import BrowserCore
import EngineKit
import Foundation

/// Page zoom with Chrome's steps, remembered per site (host).
@MainActor
final class ZoomController {
    static let settingKey = "essentials.zoomBySite"
    nonisolated static let steps: [Double] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5]

    private let tabs: TabManager
    private let toaster: Toaster?
    private(set) var zoomBySite: [String: Double] = [:]
    /// Host each live tab was last zoomed for, so navigation within a site never fights the user.
    private var appliedHost: [SidebarItemID: String] = [:]
    private var loaded = false

    init(tabs: TabManager, toaster: Toaster?) {
        self.tabs = tabs
        self.toaster = toaster
    }

    nonisolated static func site(of url: URL?) -> String? {
        guard let url, let host = url.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    nonisolated static func step(from factor: Double, by delta: Int) -> Double {
        if delta > 0 { return steps.first { $0 > factor + 0.001 } ?? steps.last! }
        return steps.last { $0 < factor - 0.001 } ?? steps.first!
    }

    func load() async {
        guard !loaded else { return }
        loaded = true
        zoomBySite = (try? await tabs.store.setting(Self.settingKey, as: [String: Double].self)) ?? [:]
    }

    func zoomIn() async { await change { Self.step(from: $0, by: 1) } }
    func zoomOut() async { await change { Self.step(from: $0, by: -1) } }
    func reset() async { await change { _ in 1 } }

    private func change(_ transform: (Double) -> Double) async {
        await load()
        guard let tab = tabs.activeTab else { return }
        let factor = transform(tab.state.zoomFactor)
        tab.setZoom(factor)
        if let site = Self.site(of: tab.state.url) {
            zoomBySite[site] = abs(factor - 1) < 0.001 ? nil : factor
            if let id = tabs.activeItemID { appliedHost[id] = site }
            // Other open tabs on the same site follow, as in Chrome.
            for (id, state) in tabs.tabStates where id != tabs.activeItemID && Self.site(of: state.url) == site {
                tabs.liveTab(for: id)?.setZoom(factor)
            }
            try? await tabs.store.setSetting(Self.settingKey, to: zoomBySite)
        }
        toaster?.show("\(Int((factor * 100).rounded()))%", icon: "plus.magnifyingglass")
    }

    /// Applies the remembered zoom to tabs that moved to another site.
    func tabStatesChanged() async {
        await load()
        for (id, state) in tabs.tabStates {
            guard let site = Self.site(of: state.url), appliedHost[id] != site,
                  let tab = tabs.liveTab(for: id) else { continue }
            appliedHost[id] = site
            let wanted = zoomBySite[site] ?? 1
            if abs(tab.state.zoomFactor - wanted) > 0.001 { tab.setZoom(wanted) }
        }
    }
}
