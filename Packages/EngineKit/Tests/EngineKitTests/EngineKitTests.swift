import AppKit
@testable import EngineKit
import Testing

// Contract tests for the EngineKit API, run against FakeEngine. They pin down
// behaviour every engine implementation (and every feature) relies on.

@MainActor
private func makeEngine() throws -> (FakeEngine, FakeProfile) {
    let engine = FakeEngine()
    try engine.start(EngineConfig(rootStorageURL: URL(fileURLWithPath: "/tmp/keystone-tests")))
    let profile = engine.makeProfile(id: "p1", storageURL: URL(fileURLWithPath: "/tmp/keystone-tests/p1"))
    return (engine, try #require(profile as? FakeProfile))
}

@MainActor
private final class RecordingDelegate: EngineTabDelegate {
    var newTabs: [(URL, NewTabDisposition)] = []
    var popups: [PopupRequest] = []
    var navigationDecision: NavigationDecision = .allow
    var permissionAnswer: PermissionDecision? = .allow
    var permissionRequests: [PermissionRequest] = []
    var downloads: [DownloadStatus] = []
    var closed = 0
    var crashes: [RenderProcessGoneReason] = []

    func tab(_ tab: any EngineTab, wantsNewTab url: URL, disposition: NewTabDisposition, userGesture: Bool) {
        newTabs.append((url, disposition))
    }
    func tab(_ tab: any EngineTab, didOpenPopup popup: any EngineTab, request: PopupRequest) {
        popups.append(request)
    }
    func tab(_ tab: any EngineTab, shouldNavigate request: NavigationRequest) -> NavigationDecision {
        navigationDecision
    }
    func tab(_ tab: any EngineTab, permissionRequest request: PermissionRequest) async -> PermissionDecision? {
        permissionRequests.append(request)
        return permissionAnswer
    }
    func tab(_ tab: any EngineTab, downloadDidUpdate download: any EngineDownload) {
        downloads.append(download.status)
    }
    func tab(_ tab: any EngineTab, renderProcessGone reason: RenderProcessGoneReason) { crashes.append(reason) }
    func tabDidClose(_ tab: any EngineTab) { closed += 1 }
}

@MainActor
@Test func engineStartsOnceAndReusesProfiles() throws {
    let (engine, profile) = try makeEngine()
    #expect(throws: EngineError.alreadyStarted) {
        try engine.start(EngineConfig(rootStorageURL: URL(fileURLWithPath: "/tmp")))
    }
    let again = engine.makeProfile(id: "p1", storageURL: try #require(profile.storageURL))
    #expect(again === profile)
    #expect(!profile.isIncognito)
}

/// One id, two kinds of profile, made in either order: a private page must never get the saved one.
@MainActor
@Test(arguments: [true, false]) func incognitoAndSavedProfilesWithOneIDStayApart(savedFirst: Bool) throws {
    let engine = FakeEngine()
    let folder = URL(fileURLWithPath: "/tmp/p")
    let early = savedFirst ? engine.makeProfile(id: "p", storageURL: folder) : engine.makeIncognitoProfile(id: "p")
    let late = savedFirst ? engine.makeIncognitoProfile(id: "p") : engine.makeProfile(id: "p", storageURL: folder)
    let (saved, incognito) = savedFirst ? (early, late) : (late, early)
    #expect(saved !== incognito)
    #expect(saved.storageURL == folder)
    #expect(incognito.isIncognito)
    _ = saved.makeTab(url: nil, options: TabOptions())
    _ = incognito.makeTab(url: nil, options: TabOptions())
    #expect(engine.allTabs.count == 2)

    engine.discardProfile(id: "p")
    #expect(engine.makeProfile(id: "p", storageURL: folder) === saved, "only the incognito one is forgotten")
    #expect(engine.makeIncognitoProfile(id: "p") !== incognito)
}

@MainActor
@Test func incognitoProfilesHaveNoStorageAndAreForgottenWhenDiscarded() async throws {
    let (engine, normal) = try makeEngine()
    let profile = engine.makeIncognitoProfile(id: "private")
    #expect(profile.storageURL == nil)
    #expect(profile.isIncognito)
    #expect(engine.makeIncognitoProfile(id: "private") === profile)

    let site = URL(string: "https://a.example/")!
    await profile.cookies.setCookie(EngineCookie(name: "k", value: "v", domain: "a.example"), for: site)
    #expect(await normal.cookies.cookies(for: nil).isEmpty)
    profile.permissions.set(.allow, for: "https://a.example", kind: .camera)

    engine.discardProfile(id: "private")
    #expect(engine.incognitoProfiles.isEmpty)
    #expect(engine.profiles.keys.sorted() == ["p1"])
    let next = engine.makeIncognitoProfile(id: "private")
    #expect(next !== profile)
    #expect(await next.cookies.cookies(for: nil).isEmpty)
    #expect(next.permissions.decisions.isEmpty)
}

@MainActor
@Test func navigationUpdatesStateAndHistory() throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: URL(string: "https://a.example/"))
    #expect(tab.state.url?.host() == "a.example")
    #expect(!tab.state.isLoading)
    #expect(!tab.state.canGoBack)

    tab.load(URL(string: "https://b.example/")!)
    #expect(tab.state.canGoBack)
    tab.goBack()
    #expect(tab.state.url?.host() == "a.example")
    #expect(tab.state.canGoForward)
    tab.goForward()
    #expect(tab.state.url?.host() == "b.example")
}

@MainActor
@Test func historyURLReportsTheNeighbouringPagesWithoutMoving() throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: URL(string: "https://a.example/"))
    #expect(tab.historyURL(.back) == nil)
    #expect(tab.historyURL(.forward) == nil)
    tab.load(URL(string: "https://b.example/")!)
    tab.load(URL(string: "https://c.example/")!)
    tab.goBack()
    #expect(tab.historyURL(.back)?.host() == "a.example")
    #expect(tab.historyURL(.forward)?.host() == "c.example")
    #expect(tab.state.url?.host() == "b.example")
}

@MainActor
@Test func backHistoryListsNearestFirstAndJumpsStraightToAnEntry() async throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: URL(string: "https://a.example/"))
    #expect(await tab.backHistory().isEmpty)
    for host in ["b", "c", "d"] { tab.load(URL(string: "https://\(host).example/")!) }

    let entries = await tab.backHistory()
    #expect(entries.map { $0.url.host() } == ["c.example", "b.example", "a.example"])

    let first = try #require(entries.last)
    tab.goBack(to: first)
    #expect(tab.state.url == first.url)
    #expect(!tab.state.canGoBack)
    for host in ["b", "c", "d"] {
        tab.goForward()
        #expect(tab.state.url?.host() == "\(host).example")
    }
    #expect(!tab.state.canGoForward)

    tab.goBack(to: NavigationEntry(id: 9, url: first.url, title: ""))  // gone: stays put
    #expect(tab.state.url?.host() == "d.example")
}

@MainActor
@Test func stateStreamYieldsCurrentValueThenChangesAndFinishesOnClose() async throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: URL(string: "https://a.example/"))
    let stream = tab.stateUpdates()
    tab.setZoom(1.5)
    tab.close()

    var seen: [TabState] = []
    for await state in stream { seen.append(state) }
    #expect(seen.first?.url?.host() == "a.example")
    #expect(seen.last?.zoomFactor == 1.5)
}

@MainActor
@Test func independentStreamsBothReceiveUpdates() async throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: nil)
    let first = tab.stateUpdates()
    let second = tab.stateUpdates()
    tab.setMuted(true)
    tab.close()
    var firstCount = 0, secondCount = 0
    for await state in first where state.isMuted { firstCount += 1 }
    for await state in second where state.isMuted { secondCount += 1 }
    #expect(firstCount == 1 && secondCount == 1)
}

@MainActor
@Test func delegateDecidesPageInitiatedNavigation() throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: URL(string: "https://a.example/"))
    let delegate = RecordingDelegate()
    tab.delegate = delegate

    delegate.navigationDecision = .cancel
    tab.simulateNavigation(to: URL(string: "https://blocked.example/")!)
    #expect(tab.state.url?.host() == "a.example")

    delegate.navigationDecision = .openInNewTab(.background)
    tab.simulateNavigation(to: URL(string: "https://elsewhere.example/")!)
    #expect(tab.state.url?.host() == "a.example")
    #expect(delegate.newTabs.map { $0.0.host() } == ["elsewhere.example"])
    #expect(delegate.newTabs.first?.1 == .background)
}

@MainActor
@Test func popupsAreRealTabsInTheSameProfile() throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: URL(string: "https://app.example/"))
    let delegate = RecordingDelegate()
    tab.delegate = delegate
    let popup = tab.simulatePopup(URL(string: "https://accounts.example/oauth")!)
    #expect(delegate.popups.count == 1)
    #expect(popup.profile === profile)
    #expect(profile.tabs.count == 2)
}

@MainActor
@Test func storedPermissionDecisionsSkipTheDelegate() async throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: URL(string: "https://meet.example/"))
    let delegate = RecordingDelegate()
    tab.delegate = delegate

    let first = await tab.simulatePermissionRequest(origin: "https://meet.example", kinds: [.camera])
    #expect(first == .allow)
    #expect(delegate.permissionRequests.count == 1)

    profile.permissions.set(.deny, for: "https://meet.example", kind: .camera)
    let second = await tab.simulatePermissionRequest(origin: "https://meet.example", kinds: [.camera])
    #expect(second == .deny)
    #expect(delegate.permissionRequests.count == 1)
}

@MainActor
@Test func permissionStoreReportsChanges() {
    let store = PermissionStore()
    var changes: [PermissionStore.Key?] = []
    store.onChange = { changes.append($0) }
    store.set(.allow, for: "https://a.example", kind: .geolocation)
    store.removeAll()
    #expect(changes.count == 2)
    #expect(changes.last! == nil)
    #expect(store.decision(for: "https://a.example", kind: .geolocation) == nil)
}

@MainActor
@Test func downloadsReportEveryTransition() throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: nil)
    let delegate = RecordingDelegate()
    tab.delegate = delegate
    let download = tab.simulateDownload(url: URL(string: "https://a.example/f.zip")!, suggestedFileName: "f.zip")
    #expect(download.destination?.lastPathComponent == "f.zip")
    download.simulateProgress(500)
    download.pause()
    download.resume()
    download.simulateProgress(1000)
    download.cancel()  // no effect once complete
    #expect(delegate.downloads == [.inProgress, .inProgress, .paused, .inProgress, .complete])
}

@MainActor
@Test func unloadKeepsIdentityAndRestoreReloads() throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: URL(string: "https://a.example/page")!)
    let view = tab.view
    tab.unload()
    #expect(tab.state.isUnloaded)
    #expect(tab.state.url?.path() == "/page")
    tab.restore()
    #expect(!tab.state.isUnloaded)
    #expect(tab.view === view)
}

@MainActor
@Test func closeNotifiesDelegateOnceAndRemovesFromProfile() throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: nil)
    let delegate = RecordingDelegate()
    tab.delegate = delegate
    tab.close()
    tab.close()
    #expect(delegate.closed == 1)
    #expect(profile.tabs.isEmpty)
}

@MainActor
@Test func javaScriptAndCSSAreRecorded() async throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: nil)
    tab.javaScriptHandler = { $0 == "1+2" ? 3 : nil }
    let result = try await tab.executeJavaScript("1+2") as? Int
    #expect(result == 3)
    let key = try await tab.insertCSS("body{color:red}")
    #expect(tab.injectedCSS[key] == "body{color:red}")
    await tab.removeCSS(key)
    #expect(tab.injectedCSS.isEmpty)
    tab.close()
    await #expect(throws: EngineError.tabClosed) { _ = try await tab.executeJavaScript("1") }
}

@MainActor
@Test func findCountsMatches() async throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: nil)
    tab.content = "Needle in a haystack, another needle."
    let result = await tab.find("needle", forward: true, matchCase: false)
    #expect(result == FindResult(matchCount: 2, activeMatch: 1))
    let none = await tab.find("needle", forward: true, matchCase: true)
    #expect(none.matchCount == 1)
}

@MainActor
@Test func crashMarksStateAndTellsDelegate() throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: URL(string: "https://a.example/"))
    let delegate = RecordingDelegate()
    tab.delegate = delegate
    tab.simulateCrash(.outOfMemory)
    #expect(tab.state.isCrashed)
    #expect(delegate.crashes == [.outOfMemory])
    tab.reload()
    #expect(!tab.state.isCrashed)
}

@MainActor
@Test func fakeViewShowsTheURL() throws {
    let (_, profile) = try makeEngine()
    let tab = profile.makeFakeTab(url: URL(string: "https://shown.example/"))
    #expect(tab.fakeView.displayedText.contains("https://shown.example/"))
}

@MainActor
@Test func requestFilterIsConsulted() throws {
    let (engine, _) = try makeEngine()
    engine.requestFilter = ClosureRequestFilter { $0.url.host()?.hasSuffix("ads.example") == true ? .block : .allow }
    let blocked = FilterRequest(url: URL(string: "https://cdn.ads.example/x.js")!, resourceType: .script,
                                initiator: "https://news.example", tabID: nil)
    #expect(engine.filter(blocked) == .block)
    #expect(engine.filter(FilterRequest(url: URL(string: "https://news.example/")!, resourceType: .mainFrame,
                                        initiator: nil, tabID: nil)) == .allow)
}

@MainActor
@Test func cookiesAndClearData() async throws {
    let (_, profile) = try makeEngine()
    let url = URL(string: "https://a.example/")!
    await profile.cookies.setCookie(EngineCookie(name: "sid", value: "1", domain: "a.example"), for: url)
    #expect(await profile.cookies.cookies(for: url).count == 1)
    profile.permissions.set(.allow, for: "https://a.example", kind: .camera)
    await profile.clearData([.cookies, .permissions])
    #expect(await profile.cookies.cookies(for: nil).isEmpty)
    #expect(profile.permissions.decisions.isEmpty)
}
