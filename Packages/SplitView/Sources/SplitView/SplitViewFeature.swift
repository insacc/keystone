import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit

/// Split View: two to four tabs side by side in one sidebar row.
@MainActor
public struct SplitViewFeature: KeystoneFeature {
    public static let id = "split-view"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        let feature = SplitViewComponents(tabs: shell.tabManager, overlays: registry.overlays)
        feature.install(in: registry)
    }
}

/// Everything the feature owns for one shell; kept alive by the closures it installs.
@MainActor
final class SplitViewComponents {
    static let dropOverlayID = "splitview.dropzones"

    let tabs: TabManager
    let controller: SplitController
    weak var overlays: OverlayHost?
    private var containers: [SidebarItemID: SplitContainerView] = [:]
    private var observers: [NSObjectProtocol] = []
    private var clickMonitor: Any?
    private var ratioSave: Task<Void, Never>?

    init(tabs: TabManager, overlays: OverlayHost?) {
        self.tabs = tabs
        self.overlays = overlays
        controller = SplitController(tabs: tabs)
    }

    func install(in registry: FeatureRegistry) {
        registry.keepAlive(self)
        let controller = controller
        tabs.pageGroup = { [weak controller] id in controller?.pageGroup(id) ?? [id] }
        registry.pageContent = { [weak self] id in self?.pageView(for: id) }
        registry.commands.register(Command(id: "split.withRecent", title: "Split View with Recent Tab",
                                           keywords: ["split", "side by side"],
                                           shortcut: KeyboardShortcut("d", modifiers: [.command, .shift]),
                                           menu: .view, menuGroup: 6,
                                           isEnabled: { [weak self] in self?.tabs.activeItemID != nil },
                                           action: { Task { await controller.splitWithRecent() } }))
        registry.commands.register(Command(id: "split.separate", title: "Separate Split View",
                                           keywords: ["split", "unsplit"], menu: .view, menuGroup: 6,
                                           isEnabled: { [weak self] in self?.activeSplit != nil },
                                           action: { [weak self] in
                                               guard let split = self?.activeSplit else { return }
                                               Task { await controller.separate(split.id) }
                                           }))
        registry.commands.register(Command(id: "split.toggleLayout", title: "Toggle Split View Layout",
                                           keywords: ["split", "vertical", "horizontal"], menu: .view, menuGroup: 6,
                                           isEnabled: { [weak self] in self?.activeSplit != nil },
                                           action: { [weak self] in
                                               guard let split = self?.activeSplit else { return }
                                               Task { await controller.toggleOrientation(split.id) }
                                           }))
        registerCloseCommand(in: registry)
        registry.sidebarItemMenu.register("split-view") { [weak self] item in self?.menuItems(for: item) ?? [] }
        watchDrags()
        watchClicks()
        registry.onTearDown { [weak self] in self?.stopWatching() }
    }

    /// The app outlives an incognito session; what listens app-wide must not pile up.
    private func stopWatching() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    /// Replaces AppShell's ⌘W: in a split it closes the focused pane and keeps the rest.
    private func registerCloseCommand(in registry: FeatureRegistry) {
        let controller = controller
        let tabs = tabs
        registry.commands.register(Command(id: "tab.close", title: "Close Tab", shortcut: KeyboardShortcut("w"),
                                           menu: .file, menuGroup: 1,
                                           isEnabled: { tabs.activeItemID != nil },
                                           action: { [weak self] in
                                               let pane = self?.activeSplit == nil ? nil : tabs.activeItemID
                                               Task {
                                                   if let pane {
                                                       await controller.closePane(pane)
                                                   } else {
                                                       await tabs.closeActive()
                                                   }
                                               }
                                           }))
    }

    var activeSplit: SidebarItem? { tabs.activeItemID.flatMap(controller.split(containing:)) }

    // MARK: Sidebar menu

    func menuItems(for item: SidebarItem) -> [SidebarItemMenuItem] {
        let controller = controller
        if item.kind == .split {
            return [
                SidebarItemMenuItem(title: "Separate") { Task { await controller.separate(item.id) } },
                SidebarItemMenuItem(title: "Toggle Layout") { Task { await controller.toggleOrientation(item.id) } },
            ]
        }
        // A tab outside the active tab's split can join it (or start one with it).
        guard item.kind == .tab, let active = tabs.activeItemID, active != item.id else { return [] }
        if let parent = item.parentID, parent == controller.split(containing: active)?.id { return [] }
        let open = SidebarItemMenuItem(title: "Open in Split View") {
            Task { await controller.drop(item.id, on: active, edge: .right) }
        }
        return [open]
    }

    // MARK: Page

    /// The split's panes when the active tab is in one; nil shows the tab alone.
    func pageView(for id: SidebarItemID) -> NSView? {
        guard let split = controller.split(containing: id) else { return nil }
        let panes = controller.panes(of: split.id)
        let entries = panes.compactMap { pane -> SplitContainerView.Entry? in
            guard let tab = tabs.liveTab(for: pane.id) else { return nil }
            let state = tabs.tabStates[pane.id]
            let host = state?.url?.host() ?? URL(string: pane.currentURL ?? "")?.host() ?? pane.displayTitle
            return SplitContainerView.Entry(id: pane.id, view: tab.view, title: host)
        }
        // Panes still coming up (TabManager creates them on show): refresh once they exist.
        if entries.count < panes.count {
            Task { @MainActor [weak self] in self?.tabs.refreshPageGroup() }
            if entries.isEmpty { return nil }
        }
        let container = containers[split.id] ?? makeContainer(split.id)
        container.update(entries: entries, layout: controller.layout(of: split), focused: tabs.activeItemID)
        return container
    }

    private func makeContainer(_ splitID: SidebarItemID) -> SplitContainerView {
        let container = SplitContainerView(splitID: splitID)
        container.onClosePane = { [weak self] pane in Task { await self?.controller.closePane(pane) } }
        container.onRatiosChanged = { [weak self] ratios in
            self?.ratioSave?.cancel()
            self?.ratioSave = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await self?.controller.setRatios(ratios, for: splitID)
            }
        }
        containers[splitID] = container
        return container
    }

    /// A click in another pane focuses it (the URL bar and shortcuts follow). Any click
    /// also clears leftover drop zones; one aimed at their panel is used up by that.
    private func watchClicks() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            let swallow = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                let hitStalePanel = self.dismissStaleDropZones(for: event)
                self.focusPane(at: event)
                return hitStalePanel
            }
            return swallow ? nil : event
        }
    }

    private func focusPane(at event: NSEvent) {
        guard let split = activeSplit, let container = containers[split.id], container.window === event.window else { return }
        for pane in container.panes where pane.id != tabs.activeItemID {
            let point = pane.convert(event.locationInWindow, from: nil)
            if pane.bounds.contains(point) {
                Task { await tabs.activate(pane.id) }
                return
            }
        }
    }

    // MARK: Drag to split

    private func watchDrags() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: SidebarDrag.began, object: nil, queue: .main) { [weak self] note in
            let id = note.object as? String
            MainActor.assumeIsolated { self?.showDropZones(dragging: id.map(SidebarItemID.init)) }
        })
        observers.append(center.addObserver(forName: SidebarDrag.ended, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.overlays?.hide(Self.dropOverlayID) }
        })
    }

    /// A mouse-down can't happen during a sidebar drag (the button is held), so drop zones
    /// still on screen at a click are left over from a drag whose end was never reported.
    /// Returns true when the click was aimed at the leftover panel.
    @discardableResult
    func dismissStaleDropZones(for event: NSEvent) -> Bool {
        guard let overlays, overlays.isShowing(Self.dropOverlayID) else { return false }
        let hitPanel = event.window != nil && event.window === overlays.panel(Self.dropOverlayID)
        overlays.hide(Self.dropOverlayID)
        return hitPanel
    }

    private func showDropZones(dragging: SidebarItemID?) {
        guard let overlays, let active = tabs.activeItemID, let dragging,
              tabs.item(dragging)?.kind == .tab else { return }
        let size = (activeSplit.flatMap { containers[$0.id] } ?? tabs.activeTab?.view)?.bounds.size ?? .zero
        guard size.width > 0, size.height > 0 else { return }
        let paneCount = activeSplit.map { controller.panes(of: $0.id).count } ?? 1
        let isActiveTab = dragging == active
        let zones = DropZoneView(frame: NSRect(origin: .zero, size: size))
        // The tab on screen splits with the most recent other one; a split takes up to four.
        zones.acceptsDrops = isActiveTab
            ? activeSplit == nil && controller.mostRecentTab(besides: active) != nil
            : paneCount < SplitLayout.maxPanes
        zones.axis = activeSplit.map { controller.layout(of: $0).orientation }
        zones.share = 1 / CGFloat(paneCount + 1)
        let controller = controller
        zones.onDrop = { [weak overlays] id, edge in
            overlays?.hide(Self.dropOverlayID)
            Task {
                if isActiveTab {
                    await controller.dropActive(id, edge: edge)
                } else {
                    await controller.drop(id, on: active, edge: edge)
                }
            }
        }
        // Only while the panel still shows these zones: a late end can't close a newer overlay.
        zones.onDragEnded = { [weak overlays, weak zones] in
            guard let overlays, let zones, overlays.panel(Self.dropOverlayID)?.contentView === zones else { return }
            overlays.hide(Self.dropOverlayID)
        }
        overlays.showView(Self.dropOverlayID, view: zones, at: .page(CGRect(origin: .zero, size: size)),
                          options: .init(takesFocus: false, dismissOnOutsideClick: false, cornerRadius: CornerRadius.card,
                                         hasShadow: false))
        guard let panel = overlays.panel(Self.dropOverlayID) else { return }
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // Set explicitly, so the panel takes events whatever its pixels' alpha.
        panel.ignoresMouseEvents = false
        // The revealed sidebar (and any other overlay) stays above the drop zones.
        for id in overlays.visibleIDs where id != Self.dropOverlayID {
            overlays.panel(id)?.order(.above, relativeTo: panel.windowNumber)
        }
    }
}
