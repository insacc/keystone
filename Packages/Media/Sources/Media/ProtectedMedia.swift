import AppKit
import AppShell
import EngineKit
import Observation

/// A browser with DRM support that can open a page Keystone can't play.
struct FallbackBrowser: Identifiable, Equatable {
    /// The bundle identifier.
    let id: String
    let name: String
    let appURL: URL
}

/// Protected (DRM) media can't play in Keystone: it ships without Google's
/// Widevine module, which needs a licence agreement. This model spots pages that
/// need it, from a list of known sites or a rejected key system request, and
/// opens them in a browser that can play them.
@MainActor
@Observable
final class ProtectedMediaModel {
    /// Streaming sites that need DRM on every page, subdomains included.
    nonisolated static let knownDomains = [
        "netflix.com", "disneyplus.com", "primevideo.com", "hulu.com", "max.com", "hbomax.com",
        "peacocktv.com", "paramountplus.com", "crunchyroll.com", "tv.apple.com",
        "music.apple.com", "open.spotify.com", "listen.tidal.com",
    ]

    /// Sites that need DRM only under one path.
    nonisolated static let knownPathPrefixes: [(domain: String, prefix: String)] = [
        ("amazon.com", "/gp/video"), ("amazon.co.uk", "/gp/video"), ("amazon.de", "/gp/video"),
    ]

    /// Browsers offered, in order; the first installed one is the button's own action.
    static let candidates: [(id: String, name: String)] = [
        ("com.apple.Safari", "Safari"),
        ("com.google.Chrome", "Google Chrome"),
        ("com.microsoft.edgemac", "Microsoft Edge"),
        ("org.mozilla.firefox", "Firefox"),
        ("com.brave.Browser", "Brave"),
        ("company.thebrowser.Browser", "Arc"),
    ]

    @ObservationIgnored let tabs: TabManager
    /// The host each tab was on when its page was refused a key system.
    private(set) var flaggedHost: [TabID: String] = [:]
    /// The page each tab was last given the watch script on.
    @ObservationIgnored private var injectedURL: [TabID: URL] = [:]

    /// Finds an app by bundle identifier. Replaced in tests.
    @ObservationIgnored var applicationURL: (String) -> URL? = {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
    }
    /// Opens a page in the app at a URL. Replaced in tests. Always names the app: a plain
    /// `open(url)` comes straight back here when Keystone is the default browser.
    @ObservationIgnored var openPage: (_ page: URL, _ appURL: URL) async throws -> Void = { page, appURL in
        _ = try await NSWorkspace.shared.open([page], withApplicationAt: appURL,
                                              configuration: NSWorkspace.OpenConfiguration())
    }

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    // MARK: Which pages need the fallback

    nonisolated static func isKnownProtectedSite(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        func matches(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if host == "tidal.com" {
            let path = url.path()
            return path.isEmpty || path == "/"
        }
        return knownDomains.contains(where: matches)
            || knownPathPrefixes.contains { matches($0.domain) && url.path().hasPrefix($0.prefix) }
    }

    /// The active page's URL when it needs another browser to play, else nil.
    var activeURLNeedsFallback: URL? {
        guard let url = tabs.activeTabState?.url, Self.isWebPage(url) else { return nil }
        if Self.isKnownProtectedSite(url) { return url }
        guard let id = tabs.activeTab?.id, let flagged = flaggedHost[id],
              flagged == url.host()?.lowercased() else { return nil }
        return url
    }

    private nonisolated static func isWebPage(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    // MARK: Runtime detection

    nonisolated static let detectionPrefix = "keystone:protected-media-unsupported"

    /// Logs `detectionPrefix` when the page is refused a DRM key system while it has a
    /// media element. The page still gets the original rejection.
    nonisolated static let watchScript = """
    (() => {
      if (window.__keystoneProtectedMediaWatch) return;
      window.__keystoneProtectedMediaWatch = true;
      const original = Navigator.prototype.requestMediaKeySystemAccess;
      if (typeof original !== 'function') return;
      Navigator.prototype.requestMediaKeySystemAccess = function (keySystem, configs) {
        return original.call(this, keySystem, configs).catch((error) => {
          if (keySystem !== 'org.w3.clearkey' && document.querySelector('video, audio') !== null) {
            console.warn('\(detectionPrefix) ' + keySystem);
          }
          throw error;
        });
      };
    })();
    """

    /// Gives the active tab the watch script once its page has loaded.
    func update() {
        guard let tab = tabs.activeTab else { return }
        let state = tab.state
        if state.isLoading {
            injectedURL[tab.id] = nil  // a reload drops the script, so the same URL needs it again
            return
        }
        guard let url = state.url, Self.isWebPage(url), injectedURL[tab.id] != url else { return }
        injectedURL[tab.id] = url
        // A failure only means no runtime detection on this page.
        Task { _ = try? await tab.executeJavaScript(Self.watchScript) }
    }

    func consoleMessage(_ tab: any EngineTab, _ message: ConsoleMessage) {
        guard message.message.hasPrefix(Self.detectionPrefix), let host = tab.state.url?.host() else { return }
        flaggedHost[tab.id] = host.lowercased()
    }

    func tabClosed(_ tab: any EngineTab) {
        flaggedHost[tab.id] = nil
        injectedURL[tab.id] = nil
    }

    // MARK: Opening elsewhere

    /// The candidates on this Mac, in order. The first is the primary one.
    func installedBrowsers() -> [FallbackBrowser] {
        Self.candidates.compactMap { candidate in
            applicationURL(candidate.id).map { FallbackBrowser(id: candidate.id, name: candidate.name, appURL: $0) }
        }
    }

    /// Opens a page in another browser; the Keystone tab stays as it is. False when it failed.
    func open(_ url: URL, in browser: FallbackBrowser) async -> Bool {
        do {
            try await openPage(url, browser.appURL)
            return true
        } catch {
            return false
        }
    }

    func openActiveInPrimary() async {
        guard let url = activeURLNeedsFallback, let primary = installedBrowsers().first else { return }
        _ = await open(url, in: primary)
    }
}
