import AppKit
import AppShell
import BrowserCore
import EngineKit
import SwiftUI

/// Little Arc (a small window for links from other apps), Peek (cross-site
/// links from pinned tabs and Favorites as an overlay card) and the "open
/// external links in" setting.
@MainActor
public struct LittleArcFeature: KeystoneFeature {
    public static let id = "little-arc"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        LittleArcComponents(tabs: shell.tabManager, overlays: registry.overlays).install(in: registry)
    }
}

/// Everything the feature owns for one shell; kept alive by the closures it installs.
@MainActor
final class LittleArcComponents {
    static let peekOverlayID = "little-arc.peek"

    let tabs: TabManager
    weak var overlays: OverlayHost?
    private(set) var windows: [LittleArcWindowController] = []
    private(set) var peek: PeekView?
    private var escMonitor: Any?
    /// Cached settings (the router and the navigation hook are synchronous).
    var target: ExternalLinkTarget = .littleArc
    var peekEnabled = true
    private var favoriteHosts: Set<String> = []

    init(tabs: TabManager, overlays: OverlayHost?) {
        self.tabs = tabs
        self.overlays = overlays
    }

    func install(in registry: FeatureRegistry) {
        registry.keepAlive(self)
        registry.externalLinks.register("little-arc", order: 1000) { [weak self] _ in self?.target.destination }
        registry.externalLinks.presentLittleArc = { [weak self] link in self?.open(link.url) }
        tabs.eventHooks.shouldNavigate = { [weak self] tab, request in self?.decide(tab, request) }
        registry.commands.register(Command(id: "littleArc.new", title: "New Little Arc Window",
                                           keywords: ["little arc", "mini", "quick"],
                                           shortcut: KeyboardShortcut("n", modifiers: [.command, .option]),
                                           menu: .file, menuGroup: 0) { [weak self] in
            self?.open(nil)
        })
        registry.settingsPanes.register(SettingsPane(id: "links", title: "Links", icon: "link", order: 5) { [weak self] in
            LinkSettingsView(components: self)
        })
        Task { await loadSettings() }
    }

    func loadSettings() async {
        let store = tabs.store
        target = (try? await store.setting(ExternalLinkTarget.settingKey, as: ExternalLinkTarget.self)) ?? .littleArc
        peekEnabled = (try? await store.setting(PeekSettings.enabledKey, as: Bool.self)) ?? true
        await refreshFavorites()
    }

    func setTarget(_ value: ExternalLinkTarget) {
        target = value
        Task { try? await tabs.store.setSetting(ExternalLinkTarget.settingKey, to: value) }
    }

    func setPeekEnabled(_ value: Bool) {
        peekEnabled = value
        Task { try? await tabs.store.setSetting(PeekSettings.enabledKey, to: value) }
    }

    private func refreshFavorites() async {
        let favorites = (try? await tabs.store.favorites()) ?? []
        favoriteHosts = Set(favorites.compactMap { PeekPolicy.host($0.url) })
    }

    // MARK: Little Arc

    /// A Little Arc window for `url`, or an empty one with its address field focused.
    @discardableResult
    func open(_ url: URL?) -> LittleArcWindowController? {
        guard let tab = tabs.makeDetachedTab(url: url) else { return nil }
        let controller = LittleArcWindowController(tab: tab, tabs: tabs, focusAddress: url == nil)
        controller.onClose = { [weak self] closed in self?.windows.removeAll { $0 === closed } }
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

    func decide(_ tab: any EngineTab, _ request: NavigationRequest) -> NavigationDecision? {
        guard peekEnabled, peek == nil, let id = tabs.sidebarItemID(for: tab), let item = tabs.item(id) else { return nil }
        let isFavorite = PeekPolicy.host(tab.state.url?.absoluteString ?? item.currentURL).map(favoriteHosts.contains) ?? false
        guard PeekPolicy.shouldPeek(from: tab.state.url, to: request.url, userGesture: request.userGesture,
                                    isRedirect: request.isRedirect,
                                    isPinnedOrFavorite: item.section == .pinned || isFavorite) else { return nil }
        showPeek(request.url, space: item.spaceID)
        Task { await refreshFavorites() }
        return .cancel
    }

    func showPeek(_ url: URL, space: SpaceID) {
        guard let tab = tabs.makeDetachedTab(url: url, in: space) else { return }
        let view = PeekView(tab: tab)
        view.onClose = { [weak self] in self?.closePeek(adopting: false) }
        view.onOpenAsTab = { [weak self] in self?.closePeek(adopting: true) }
        peek = view
        let size = tabs.activeTab?.view.bounds.size ?? .zero
        if let overlays, size.width > 0, size.height > 0 {
            view.frame = NSRect(origin: .zero, size: size)
            overlays.showView(Self.peekOverlayID, view: view, at: .page(CGRect(origin: .zero, size: size)),
                              options: .init(takesFocus: true, dismissOnOutsideClick: false, cornerRadius: 0,
                                             hasShadow: false),
                              onDismiss: { [weak self] in self?.closePeek(adopting: false) })
        }
        // Esc closes even while the page inside has focus.
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = event.keyCode == 53 && MainActor.assumeIsolated { self?.closePeekFromKey() ?? false }
            return handled ? nil : event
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

/// Settings → Links.
struct LinkSettingsView: View {
    weak var components: LittleArcComponents?
    @State private var target: ExternalLinkTarget = .littleArc
    @State private var peek = true

    var body: some View {
        Form {
            Picker("Open links from other apps in", selection: $target) {
                Text("Little Arc").tag(ExternalLinkTarget.littleArc)
                Text("The current space").tag(ExternalLinkTarget.currentSpace)
                ForEach(components?.tabs.spaces ?? [], id: \.id) { space in
                    Text(space.name).tag(ExternalLinkTarget.space(space.id))
                }
            }
            Toggle("Peek links from pinned tabs and Favorites", isOn: $peek)
            Text("A link to another site opens in a preview card over the page; Esc closes it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .onAppear {
            target = components?.target ?? .littleArc
            peek = components?.peekEnabled ?? true
        }
        .onChange(of: target) { components?.setTarget(target) }
        .onChange(of: peek) { components?.setPeekEnabled(peek) }
    }
}
