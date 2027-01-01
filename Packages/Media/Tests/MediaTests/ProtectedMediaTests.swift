import AppKit
import AppShell
import BrowserCore
import EngineKit
import Foundation
import JavaScriptCore
@testable import Media
import SwiftUI
import Testing

private let safariURL = URL(fileURLWithPath: "/Applications/Safari.app")
private let chromeURL = URL(fileURLWithPath: "/Applications/Google Chrome.app")

/// Records what would have been opened, so no test launches a real browser.
@MainActor
private final class FakeApplications {
    var installed = ["com.google.Chrome": chromeURL, "com.apple.Safari": safariURL]
    var opened: [(page: String, app: URL)] = []
    var fails = false

    init(_ model: ProtectedMediaModel) {
        model.applicationURL = { [self] in installed[$0] }
        model.openPage = { [self] page, appURL in
            if fails { throw CocoaError(.fileNoSuchFile) }
            opened.append((page.absoluteString, appURL))
        }
    }
}

/// Whether the registered URL bar accessory draws anything.
@MainActor
private func showsButton(_ harness: Harness) throws -> Bool {
    let accessory = try #require(harness.shell.registry.urlBarAccessories.accessories
        .first { $0.id == "media.protectedMedia" })
    #expect(accessory.placement == .trailing)
    return NSHostingView(rootView: accessory.makeView()).fittingSize.width > 1
}

@MainActor
private func waitForScript(_ tab: FakeTab, count: Int) async throws {
    for _ in 0..<100 where watchCount(tab) < count { try await Task.sleep(for: .milliseconds(10)) }
    #expect(watchCount(tab) == count)
}

@MainActor
private func watchCount(_ tab: FakeTab) -> Int {
    tab.executedScripts.count { $0.script == ProtectedMediaModel.watchScript }
}

@Test func knownProtectedSitesAreRecognised() {
    let protected = [
        "https://www.netflix.com/browse", "https://netflix.com/", "HTTPS://WWW.NETFLIX.COM/", "https://www.disneyplus.com",
        "https://open.spotify.com", "https://www.primevideo.com", "https://www.amazon.com/gp/video/storefront",
        "https://www.amazon.co.uk/gp/video", "https://tv.apple.com/show",
        "https://max.com", "https://hbomax.com", "https://hbomax.com/region-unavailable",
        "https://hbomax.com/shows/example/episodes/1", "https://www.hbomax.com/", "https://play.hbomax.com/browse",
        "https://listen.tidal.com/", "https://listen.tidal.com/album/123", "https://tidal.com", "https://tidal.com/",
        "https://tidal.com?source=player", "https://tidal.com/#player", "HTTPS://TIDAL.COM/?source=listen#player",
    ]
    for page in protected { #expect(ProtectedMediaModel.isKnownProtectedSite(URL(string: page)), "\(page)") }
    let others = [
        "https://www.spotify.com", "https://spotify.com/", "https://www.amazon.com/", "https://www.amazon.com/dp/gp/video",
        "https://www.youtube.com", "https://en.wikipedia.org", "https://notnetflix.com/", "https://netflix.com.example.org/",
        "https://nothbomax.com/", "https://hbomax.com.example.org/", "http://hbomax.com/",
        "https://www.apple.com/", "https://climax.com/", "http://www.netflix.com/", "file:///netflix.com/", "about:blank",
        "https://tidal.com/pricing", "https://tidal.com/about/", "https://www.tidal.com/", "https://support.tidal.com/",
        "http://tidal.com/", "https://nottidal.com/", "https://tidal.com.example.org/",
    ]
    for page in others { #expect(!ProtectedMediaModel.isKnownProtectedSite(URL(string: page)), "\(page)") }
    #expect(!ProtectedMediaModel.isKnownProtectedSite(nil))
}

@MainActor
@Test func tidalRedirectKeepsButtonAndOpensDestination() async throws {
    let harness = try await Harness()
    defer { harness.tabs.stop() }
    let model = harness.media.protectedMedia
    let applications = FakeApplications(model)
    let (identifier, tab) = try await harness.open("https://listen.tidal.com/")
    try await harness.settle(identifier) { !$0.isLoading && $0.url?.host() == "listen.tidal.com" }
    #expect(try showsButton(harness))

    // Model the redirect by loading its destination in the same engine tab.
    let destination = try #require(URL(string: "https://tidal.com/"))
    tab.load(destination)
    try await harness.settle(identifier) { !$0.isLoading && $0.url == destination }
    #expect(try showsButton(harness))
    await model.openActiveInPrimary()
    #expect(applications.opened.map(\.page) == [destination.absoluteString])
    #expect(applications.opened.first?.app == safariURL)
    #expect(tab.state.url == destination)
}

@MainActor
@Test func tidalRootShowsButtonOnlyWithInstalledBrowser() async throws {
    let harness = try await Harness()
    defer { harness.tabs.stop() }
    let applications = FakeApplications(harness.media.protectedMedia)
    let (identifier, _) = try await harness.open("https://tidal.com/")
    try await harness.settle(identifier) { !$0.isLoading && $0.url != nil }
    #expect(try showsButton(harness))
    applications.installed = [:]
    #expect(try !showsButton(harness))
}

@MainActor
@Test func tidalMarketingPageHidesButtonWithoutDRMRejection() async throws {
    let harness = try await Harness()
    defer { harness.tabs.stop() }
    _ = FakeApplications(harness.media.protectedMedia)
    let (identifier, _) = try await harness.open("https://tidal.com/pricing")
    try await harness.settle(identifier) { !$0.isLoading && $0.url != nil }
    #expect(try !showsButton(harness))
}

@MainActor
@Test func buttonFollowsTheActiveTab() async throws {
    let harness = try await Harness()
    let applications = FakeApplications(harness.media.protectedMedia)
    #expect(try !showsButton(harness), "no tab")
    let (netflix, _) = try await harness.open("https://www.netflix.com/browse")
    try await harness.settle(netflix) { $0.url != nil }
    #expect(try showsButton(harness))

    let (wikipedia, _) = try await harness.open("https://en.wikipedia.org")
    try await harness.settle(wikipedia) { $0.url != nil }
    #expect(try !showsButton(harness))
    await harness.tabs.activate(netflix)
    #expect(try showsButton(harness))

    applications.installed = [:]
    #expect(try !showsButton(harness), "no browser to offer")
    harness.tabs.stop()
}

/// Widths the URL bar's layout gives the address and the button when they share `room`,
/// what a sidebar leaves them after the other items.
@MainActor
private func sharedWidths(_ accessory: URLBarAccessory, room: CGFloat) -> (address: CGFloat, button: CGFloat) {
    var address: CGFloat = 0
    func record(_ proxy: GeometryProxy) -> Color {
        address = proxy.size.width
        return .clear
    }
    let row = HStack(spacing: 0) {
        GeometryReader { record($0) }
        accessory.makeView()
    }
    let host = NSHostingView(rootView: row)
    host.frame = NSRect(x: 0, y: 0, width: room, height: 36)
    host.layoutSubtreeIfNeeded()
    return (address, room - address)
}

/// The button drops the browser's name before it takes room the address needs.
@MainActor
@Test func buttonIsIconOnlyWhenTheURLBarIsTight() async throws {
    let harness = try await Harness()
    _ = FakeApplications(harness.media.protectedMedia)
    let (netflix, _) = try await harness.open("https://www.netflix.com/browse")
    try await harness.settle(netflix) { $0.url != nil }
    let accessory = try #require(harness.shell.registry.urlBarAccessories.accessories
        .first { $0.id == "media.protectedMedia" })
    let address = NSAttributedString(string: "netflix.com", attributes: [.font: NSFont.systemFont(ofSize: 13)])
        .size().width + 4  // the text field's own insets

    // Room left with a two-digit shield count in a 200 pt (narrowest) and a 240 pt (default) sidebar.
    let narrowest = sharedWidths(accessory, room: 72)
    #expect(narrowest.button > 10 && narrowest.button < 26, "the icon alone: \(narrowest)")
    let standard = sharedWidths(accessory, room: 112)
    #expect(standard.button == narrowest.button)
    #expect(standard.address >= address, "the default sidebar shows the domain whole: \(standard)")

    // The name comes back only once a long domain fits next to it.
    for room in stride(from: CGFloat(112), through: 260, by: 4) {
        let widths = sharedWidths(accessory, room: room)
        #expect(widths.button == narrowest.button || widths.address >= 105, "\(room): \(widths)")
    }
    #expect(sharedWidths(accessory, room: 260).button > 45, "the name shows in a wide sidebar")
    harness.tabs.stop()
}

@MainActor
@Test func refusedKeySystemFlagsTheTabUntilItLeavesTheHost() async throws {
    let harness = try await Harness()
    let model = harness.media.protectedMedia
    _ = FakeApplications(model)
    await harness.media.devToolbar.setEnabled(true)
    let (id, tab) = try await harness.open("http://localhost:3000/player")
    try await harness.settle(id) { $0.url != nil }
    try await waitForScript(tab, count: 1)
    tab.simulateConsole("some other warning", level: .warning)
    #expect(try !showsButton(harness))

    tab.simulateConsole("\(ProtectedMediaModel.detectionPrefix) com.widevine.alpha", level: .warning)
    #expect(model.activeURLNeedsFallback == URL(string: "http://localhost:3000/player"))
    #expect(try showsButton(harness))
    #expect(harness.media.devToolbar.errorCount(for: tab) == 0, "the toolbar doesn't count the message")

    // Another tab isn't affected.
    let (other, _) = try await harness.open("https://docs.example/")
    try await harness.settle(other) { $0.url != nil }
    #expect(model.activeURLNeedsFallback == nil)
    await harness.tabs.activate(id)
    #expect(model.activeURLNeedsFallback != nil)

    tab.load(URL(string: "https://elsewhere.example/")!)
    try await harness.settle(id) { $0.url?.host() == "elsewhere.example" }
    #expect(try !showsButton(harness))

    #expect(model.flaggedHost[tab.id] == "localhost")
    await harness.tabs.close(id)
    for _ in 0..<50 where model.flaggedHost[tab.id] != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.flaggedHost.isEmpty)
    harness.tabs.stop()
}

@MainActor
@Test func watchScriptIsInjectedOncePerLoadedPage() async throws {
    let harness = try await Harness()
    let (id, tab) = try await harness.open("https://video.example/")
    try await harness.settle(id) { !$0.isLoading && $0.url != nil }
    await harness.media.tabsChanged()
    try await waitForScript(tab, count: 1)

    // A reload of the same URL drops the script, so it goes in again, but only after the load.
    tab.completesLoadsImmediately = false
    tab.reload(ignoringCache: false)
    try await harness.settle(id) { $0.isLoading }
    #expect(watchCount(tab) == 1)
    tab.finishLoading()
    try await harness.settle(id) { !$0.isLoading }
    try await waitForScript(tab, count: 2)

    let (local, localTab) = try await harness.open("file:///tmp/page.html")
    try await harness.settle(local) { !$0.isLoading && $0.url != nil }
    try await Task.sleep(for: .milliseconds(50))
    #expect(watchCount(localTab) == 0, "web pages only")
    harness.tabs.stop()
}

/// Runs the real watch script on a stub page whose engine refuses (or grants) every
/// key system. Returns the console warnings and what the page's own promise got.
private func requestKeySystem(_ keySystem: String, mediaElement: Bool, granted: Bool = false,
                              injections: Int = 1) throws -> (warnings: [String], outcome: String) {
    let context = try #require(JSContext())
    context.evaluateScript("""
    var window = this, warnings = [], outcome = 'pending';
    var refusal = new Error('Unsupported keySystem'); refusal.name = 'NotSupportedError';
    var console = { warn: (text) => warnings.push(text) };
    var document = { querySelector: (query) => query === 'video, audio' && \(mediaElement) ? {} : null };
    function Navigator() {}
    Navigator.prototype.requestMediaKeySystemAccess = function (keySystem, configs) {
      if (this !== navigator || configs.length !== 1) return Promise.reject(new Error('wrong call'));
      return \(granted) ? Promise.resolve('access') : Promise.reject(refusal);
    };
    var navigator = new Navigator();
    """)
    for _ in 0..<injections { context.evaluateScript(ProtectedMediaModel.watchScript) }
    // Promise callbacks run before evaluateScript returns.
    context.evaluateScript("""
    navigator.requestMediaKeySystemAccess('\(keySystem)', [{}]).then(
      (access) => { outcome = access; },
      (error) => { outcome = error === refusal ? error.name : 'another error: ' + error; });
    """)
    #expect(context.exception == nil)
    return (context.evaluateScript("warnings").toArray() as? [String] ?? [],
            context.evaluateScript("outcome").toString())
}

@Test func watchScriptReportsOnlyRefusedDRMOnPagesWithMedia() throws {
    let refused = try requestKeySystem("com.widevine.alpha", mediaElement: true)
    #expect(refused.warnings == ["\(ProtectedMediaModel.detectionPrefix) com.widevine.alpha"])
    #expect(refused.outcome == "NotSupportedError", "the page gets the original error")

    let probe = try requestKeySystem("com.widevine.alpha", mediaElement: false)
    #expect(probe.warnings.isEmpty)
    #expect(probe.outcome == "NotSupportedError")

    #expect(try requestKeySystem("org.w3.clearkey", mediaElement: true).warnings.isEmpty)
    let granted = try requestKeySystem("com.widevine.alpha", mediaElement: true, granted: true)
    #expect(granted.warnings.isEmpty)
    #expect(granted.outcome == "access")

    let twice = try requestKeySystem("com.widevine.alpha", mediaElement: true, injections: 2)
    #expect(twice.warnings.count == 1, "a second injection doesn't wrap again")
}

@MainActor
@Test func pagesOpenInTheChosenBrowserAndFailuresAreReported() async throws {
    let harness = try await Harness()
    let model = harness.media.protectedMedia
    let applications = FakeApplications(model)
    let browsers = model.installedBrowsers()
    #expect(browsers.map(ProtectedMediaButton.menuTitle) == ["Open in Safari", "Open in Google Chrome"])
    let safari = try #require(browsers.first), chrome = try #require(browsers.last)
    #expect(ProtectedMediaButton.help(safari)
        == "Keystone can't play protected video or music (DRM) yet. Open this page in Safari to play it.")
    #expect(ProtectedMediaButton.failureText(safari) == "Couldn't open Safari.")

    let page = try #require(URL(string: "https://www.netflix.com/browse"))
    #expect(await model.open(page, in: chrome))
    #expect(applications.opened.last?.app == chromeURL)
    applications.fails = true
    #expect(await !model.open(page, in: safari))
    #expect(applications.opened.count == 1)

    applications.installed["com.google.Chrome"] = nil
    #expect(model.installedBrowsers().map(\.name) == ["Safari"])
    applications.installed = ["com.google.Chrome": chromeURL]
    #expect(model.installedBrowsers().first?.name == "Google Chrome", "without Safari the next one is primary")
    harness.tabs.stop()
}

@MainActor
@Test func commandOpensProtectedPagesOnly() async throws {
    let harness = try await Harness()
    let applications = FakeApplications(harness.media.protectedMedia)
    let command = try #require(harness.shell.registry.commands.command("media.openInSafari"))
    #expect(command.title == "Open Page in Safari")
    let (wikipedia, _) = try await harness.open("https://en.wikipedia.org")
    try await harness.settle(wikipedia) { $0.url != nil }
    #expect(!command.isEnabled())
    await harness.media.protectedMedia.openActiveInPrimary()
    #expect(applications.opened.isEmpty)

    let (netflix, tab) = try await harness.open("https://www.netflix.com/browse")
    try await harness.settle(netflix) { $0.url != nil }
    #expect(command.isEnabled())
    command.action()
    for _ in 0..<100 where applications.opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(applications.opened.map(\.page) == ["https://www.netflix.com/browse"])
    #expect(applications.opened.first?.app == safariURL)
    #expect(tab.state.url?.absoluteString == "https://www.netflix.com/browse", "the tab stays")
    #expect(harness.tabs.activeItemID == netflix)

    applications.installed = [:]
    #expect(!command.isEnabled())
    harness.tabs.stop()
}
