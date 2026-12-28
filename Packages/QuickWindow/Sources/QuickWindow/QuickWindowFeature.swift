import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import Observation
import SwiftUI

/// Quick Window (a small window for links from other apps), Peek (cross-site
/// links from pinned tabs and Favorites, and any ⇧-clicked link, as an overlay
/// card) and the "open external links in" setting.
@MainActor
public struct QuickWindowFeature: KeystoneFeature {
    public static let id = "quick-window"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        let components = QuickWindowComponents(tabs: shell.tabManager, overlays: registry.overlays)
        components.bringBrowserForward = { [weak shell] in
            guard let window = shell?.windowController?.window else { return }
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            (NSApp as NSApplication?)?.activate()
        }
        components.install(in: registry)
    }
}

/// Everything the feature owns for one shell; kept alive by the closures it installs.
@MainActor
final class QuickWindowComponents {
    static let peekOverlayID = "quick-window.peek"

    let tabs: TabManager
    weak var overlays: OverlayHost?
    private(set) var windows: [QuickWindowController] = []
    private(set) var peek: PeekView?
    private var escMonitor: Any?
    /// Cached settings (the router and the navigation hook are synchronous).
    var target: ExternalLinkTarget = .quickWindow
    var peekEnabled = true
    /// The latest settings save; it finishes after every earlier one.
    private(set) var settingsSave: Task<Void, Never>?
    private var favoriteHosts: Set<String> = []
    /// Raises the main browser window (installed by the feature; nil in tests).
    var bringBrowserForward: (@MainActor () -> Void)?

    init(tabs: TabManager, overlays: OverlayHost?) {
        self.tabs = tabs
        self.overlays = overlays
    }

    func install(in registry: FeatureRegistry) {
        registry.keepAlive(self)
        registry.externalLinks.register("quick-window", order: 1000) { [weak self] _ in self?.target.destination }
        registry.externalLinks.presentQuickWindow = { [weak self] link in self?.open(link.url) }
        tabs.eventHooks.shouldNavigate = { [weak self] tab, request in self?.decide(tab, request) }
        tabs.eventHooks.peek = { [weak self] url, opener, disposition in
            // ⌘⇧-click also arrives as .foreground; it means "new tab", not Peek.
            guard !NSEvent.modifierFlags.contains(.command) else { return false }
            return self?.peekNewTab(url, from: opener, disposition: disposition) ?? false
        }
        Task { [weak self, store = tabs.store] in
            do {
                for try await favorites in store.observeFavorites() { self?.setFavorites(favorites) }
            } catch {
                NSLog("QuickWindow: favorites stream ended: \(error)")
            }
        }
        registry.commands.register(Command(id: "quickWindow.new", title: "New Quick Window",
                                           keywords: ["quick window", "quick", "mini"],
                                           shortcut: KeyboardShortcut("n", modifiers: [.command, .option]),
                                           menu: .file, menuGroup: 0) { [weak self] in
            self?.open(nil)
        })
        registry.settingsPanes.register(SettingsSection(id: "links", tab: .links, title: "Quick Window", icon: "macwindow",
                                                        order: 10) { [weak self] in
            QuickWindowLinkSettingsView(components: self)
        })
        registry.settingsPanes.register(SettingsSection(id: "peek", tab: .links, title: "Peek", icon: "eye",
                                                        order: 20) { [weak self] in
            PeekSettingsView(components: self)
        })
        Task { await loadSettings() }
    }

    func loadSettings() async {
        let store = tabs.store
        target = (try? await store.setting(ExternalLinkTarget.settingKey, as: ExternalLinkTarget.self)) ?? .quickWindow
        peekEnabled = (try? await store.setting(PeekSettings.enabledKey, as: Bool.self)) ?? true
        await refreshFavorites()
    }

    func setTarget(_ value: ExternalLinkTarget) {
        target = value
        saveSetting(ExternalLinkTarget.settingKey, to: value)
    }

    func setPeekEnabled(_ value: Bool) {
        peekEnabled = value
        saveSetting(PeekSettings.enabledKey, to: value)
    }

    /// Saves run one after another: separate tasks can reach the database out
    /// of order, which would leave an older choice saved.
    private func saveSetting<Value: Encodable & Sendable>(_ key: String, to value: Value) {
        settingsSave = Task { [previous = settingsSave, store = tabs.store] in
            await previous?.value
            try? await store.setSetting(key, to: value)
        }
    }

    private func refreshFavorites() async {
        setFavorites((try? await tabs.store.favorites()) ?? [])
    }

    private func setFavorites(_ favorites: [Favorite]) {
        favoriteHosts = Set(favorites.compactMap { PeekPolicy.host($0.url) })
    }

    // MARK: Quick Window

    /// A Quick Window for `url`, or an empty one with its address field focused.
    @discardableResult
    func open(_ url: URL?) -> QuickWindowController? {
        guard let tab = tabs.makeDetachedTab(url: url) else { return nil }
        let controller = QuickWindowController(tab: tab, tabs: tabs, focusAddress: url == nil)
        controller.onClose = { [weak self] closed in self?.windows.removeAll { $0 === closed } }
        controller.onMovedToSpace = { [weak self] in self?.bringBrowserForward?() }
        windows.append(controller)
        // Each new window steps down and right from the last, like document windows.
        if windows.count > 1, let previous = windows[windows.count - 2].window, let window = controller.window {
            window.setFrameTopLeftPoint(NSPoint(x: previous.frame.minX + 24, y: previous.frame.maxY - 24))
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        (NSApp as NSApplication?)?.activate()
        return controller
    }

    // MARK: Peek

    private func isPinnedOrFavorite(_ tab: any EngineTab, _ item: SidebarItem) -> Bool {
        item.section == .pinned
            || PeekPolicy.host(tab.state.url?.absoluteString ?? item.currentURL).map(favoriteHosts.contains) ?? false
    }

    /// Same-tab navigations.
    func decide(_ tab: any EngineTab, _ request: NavigationRequest) -> NavigationDecision? {
        guard peekEnabled, let id = tabs.sidebarItemID(for: tab), let item = tabs.item(id),
              PeekPolicy.shouldPeek(from: tab.state.url, to: request.url, userGesture: request.userGesture,
                                    isRedirect: request.isRedirect,
                                    isPinnedOrFavorite: isPinnedOrFavorite(tab, item)),
              showPeek(request.url, over: item) else { return nil }
        return .cancel
    }

    /// Clicked links that ask for a new tab.
    func peekNewTab(_ url: URL, from opener: any EngineTab, disposition: NewTabDisposition) -> Bool {
        guard peekEnabled, let id = tabs.sidebarItemID(for: opener), let item = tabs.item(id),
              PeekPolicy.shouldPeekNewTab(from: opener.state.url, to: url, disposition: disposition,
                                          isPinnedOrFavorite: isPinnedOrFavorite(opener, item)) else { return false }
        return showPeek(url, over: item)
    }

    /// False when no tab could be made; the link then opens as usual.
    func showPeek(_ url: URL, over opener: SidebarItem) -> Bool {
        guard let tab = tabs.makeDetachedTab(url: url, in: opener.spaceID) else { return false }
        closePeek(adopting: false)  // a new Peek replaces an open one
        let view = PeekView(tab: tab)
        view.onClose = { [weak self] in self?.closePeek(adopting: false) }
        view.onOpenAsTab = { [weak self] in self?.closePeek(adopting: true) }
        peek = view
        let size = tabs.activeTab?.view.bounds.size ?? .zero
        if let overlays, size.width > 0, size.height > 0 {
            view.frame = NSRect(origin: .zero, size: size)
            overlays.showView(Self.peekOverlayID, view: view, at: .page(CGRect(origin: .zero, size: size)),
                              options: .init(takesFocus: true, dismissOnOutsideClick: false, cornerRadius: CornerRadius.none,
                                             hasShadow: false),
                              onDismiss: { [weak self] in self?.closePeek(adopting: false) })
        }
        // Esc closes even while the page inside has focus.
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = event.keyCode == 53 && MainActor.assumeIsolated { self?.closePeekFromKey() ?? false }
            return handled ? nil : event
        }
        closePeekWhenOpenerLeaves(view, opener: opener.id)
        return true
    }

    /// A Peek belongs to the page it covers: switching tab or space closes it.
    private func closePeekWhenOpenerLeaves(_ view: PeekView, opener: SidebarItemID) {
        guard peek === view else { return }
        guard tabs.visibleItemIDs.contains(opener) else { return closePeek(adopting: false) }
        withObservationTracking {
            _ = tabs.visibleItemIDs
        } onChange: { [weak self, weak view] in
            Task { @MainActor [weak self, weak view] in
                guard let view else { return }
                self?.closePeekWhenOpenerLeaves(view, opener: opener)
            }
        }
    }

    private func closePeekFromKey() -> Bool {
        guard peek != nil else { return false }
        closePeek(adopting: false)
        return true
    }

    /// Closes the Peek; "Open as Tab" moves its page into the space as a Today tab.
    func closePeek(adopting: Bool) {
        guard let view = peek else { return }
        peek = nil
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = nil
        view.stopObserving()
        overlays?.hide(Self.peekOverlayID)
        let tab = view.tab
        if adopting, let space = tabs.activeSpaceID {
            tab.view.removeFromSuperview()
            Task { await tabs.adopt(tab, into: space) }
        } else {
            tab.close()
        }
    }
}

/// Settings › Links › Quick Window: where links from other apps open.
struct QuickWindowLinkSettingsView: View {
    weak var components: QuickWindowComponents?
    @State private var target: ExternalLinkTarget = .quickWindow

    var body: some View {
        Picker("Open links from other apps in", selection: $target) {
            Text("A Quick Window").tag(ExternalLinkTarget.quickWindow)
            Text("The current space").tag(ExternalLinkTarget.currentSpace)
            ForEach(components?.tabs.spaces ?? [], id: \.id) { space in
                Text(space.name).tag(ExternalLinkTarget.space(space.id))
            }
        }
        .onAppear { target = components?.target ?? .quickWindow }
        .onChange(of: target) { components?.setTarget(target) }
    }
}

/// Settings › Links › Peek.
struct PeekSettingsView: View {
    weak var components: QuickWindowComponents?
    @State private var peek = true

    var body: some View {
        Toggle("Peek links from pinned tabs and Favorites", isOn: $peek)
            .onAppear { peek = components?.peekEnabled ?? true }
            .onChange(of: peek) { components?.setPeekEnabled(peek) }
        Text("A link to another site opens in a preview card over the page; Esc closes it. Shift-click peeks at any link.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
