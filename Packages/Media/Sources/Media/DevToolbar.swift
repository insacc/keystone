import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import SwiftUI

/// Developer mode: an opt-in slim toolbar over local pages (localhost, 127.0.0.1,
/// ::1, *.local) with the port, hard reload, clear site data, DevTools and the
/// console error count. Off by default; Settings › Media turns it on.
@MainActor
@Observable
final class DevToolbarModel {
    static let overlayID = "media.devToolbar"
    static let enabledKey = "media.devToolbar"
    static let size = CGSize(width: 430, height: 30)

    /// Off until the user turns it on in Settings › Media.
    private(set) var isEnabled = false
    /// Console errors per tab since its last navigation.
    private(set) var errors: [TabID: Int] = [:]
    private(set) var lastError: [TabID: String] = [:]
    @ObservationIgnored private var errorURL: [TabID: URL] = [:]
    @ObservationIgnored let tabs: TabManager
    @ObservationIgnored weak var overlays: OverlayHost?
    @ObservationIgnored private(set) var isShowing = false

    init(tabs: TabManager, overlays: OverlayHost?) {
        self.tabs = tabs
        self.overlays = overlays
    }

    nonisolated static func isLocal(_ url: URL?) -> Bool {
        guard let url, ["http", "https"].contains(url.scheme ?? ""), let host = url.host()?.lowercased() else {
            return false
        }
        return host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "::1"
            || host == "[::1]" || host == "0.0.0.0" || host.hasSuffix(".local")
    }

    nonisolated static func port(of url: URL?) -> String {
        guard let url else { return "" }
        if let port = url.port { return ":\(port)" }
        return url.scheme == "https" ? ":443" : ":80"
    }

    var activeTab: (any EngineTab)? { tabs.activeTab }
    var activeIsLocal: Bool { isEnabled && Self.isLocal(activeTab?.state.url) }

    func load() async {
        isEnabled = (try? await tabs.store.setting(Self.enabledKey, as: Bool.self)) ?? false
    }

    func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        try? await tabs.store.setSetting(Self.enabledKey, to: enabled)
        update()
    }

    func errorCount(for tab: (any EngineTab)?) -> Int {
        guard let tab else { return 0 }
        return errors[tab.id] ?? 0
    }

    func consoleMessage(_ tab: any EngineTab, _ message: ConsoleMessage) {
        resetIfNavigated(tab)
        guard message.level == .error else { return }
        errors[tab.id, default: 0] += 1
        lastError[tab.id] = message.message
    }

    private func resetIfNavigated(_ tab: any EngineTab) {
        let url = tab.state.url
        if errorURL[tab.id] != url {
            errorURL[tab.id] = url
            errors[tab.id] = 0
            lastError[tab.id] = nil
        }
    }

    /// Shows or hides the toolbar for the active tab.
    func update() {
        if let tab = activeTab { resetIfNavigated(tab) }
        let wanted = activeIsLocal
        guard wanted != isShowing else { return }
        isShowing = wanted
        guard let overlays else { return }
        if wanted {
            overlays.show(Self.overlayID, at: .page(CGRect(origin: CGPoint(x: 10, y: 10), size: Self.size)),
                          options: .init(takesFocus: false, dismissOnOutsideClick: false, cornerRadius: CornerRadius.row)) { [self] in
                DevToolbarView(model: self)
            }
        } else {
            overlays.hide(Self.overlayID)
        }
    }

    // MARK: Actions

    func hardReload() {
        activeTab?.reload(ignoringCache: true)
    }

    /// Cookies, storage, caches, IndexedDB and service workers for this site, then a hard reload.
    func clearSiteData() async {
        guard let tab = activeTab, let url = tab.state.url else { return }
        _ = await tab.profile.cookies.deleteCookies(for: url, named: nil)
        _ = try? await tab.executeJavaScript(Self.clearStorageScript, userGesture: true)
        errors[tab.id] = 0
        tab.reload(ignoringCache: true)
    }

    func showDevTools() {
        activeTab?.showDevTools()
    }

    static let clearStorageScript = """
    (async () => {
      try { localStorage.clear(); sessionStorage.clear(); } catch (e) {}
      if (window.caches) for (const key of await caches.keys()) await caches.delete(key);
      if (indexedDB.databases) for (const db of await indexedDB.databases()) indexedDB.deleteDatabase(db.name);
      if (navigator.serviceWorker) for (const r of await navigator.serviceWorker.getRegistrations()) await r.unregister();
      return true;
    })()
    """
}

struct DevToolbarView: View {
    let model: DevToolbarModel

    var body: some View {
        let tab = model.activeTab
        let errors = model.errorCount(for: tab)
        HStack(spacing: 8) {
            Image(systemName: "hammer.fill").foregroundStyle(.orange)
            Text((tab?.state.url?.host() ?? "") + DevToolbarModel.port(of: tab?.state.url))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .lineLimit(1)
            Spacer(minLength: 4)
            button("arrow.clockwise", "Hard Reload (no cache)") { model.hardReload() }
            button("trash", "Clear Site Data and Reload") { Task { await model.clearSiteData() } }
            button("wrench.and.screwdriver", "Developer Tools") { model.showDevTools() }
            Button { model.showDevTools() } label: {
                Label("\(errors)", systemImage: "exclamationmark.octagon.fill")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(errors > 0 ? Color.red : Color.secondary)
                    .padding(.horizontal, 4)
                    .frame(height: 22)
            }
            .buttonStyle(.chrome)
            .help(errors > 0 ? (tab.flatMap { model.lastError[$0.id] } ?? "") : "No console errors")
            .accessibilityLabel("\(errors) console errors")
        }
        .padding(.horizontal, 10)
        .frame(width: DevToolbarModel.size.width, height: DevToolbarModel.size.height)
        .background(.regularMaterial)
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        ChromeIconButton(symbol, label: help, size: CGSize(width: 22, height: 22), pointSize: 11, action: action)
    }
}
