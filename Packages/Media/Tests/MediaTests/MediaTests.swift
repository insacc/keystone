import AppKit
import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Media
import Testing

@MainActor
final class FakeNowPlaying: NowPlayingPublisher {
    var published: [NowPlayingInfo?] = []
    var play: (() -> Bool)?
    var pause: (() -> Bool)?
    var toggle: (() -> Bool)?

    func publish(_ info: NowPlayingInfo?, artwork: NSImage?) { published.append(info) }

    func setHandlers(play: @escaping () -> Bool, pause: @escaping () -> Bool, toggle: @escaping () -> Bool) {
        self.play = play
        self.pause = pause
        self.toggle = toggle
    }
}

@MainActor
struct Harness {
    let shell: Shell
    let media: MediaComponents
    let nowPlaying = FakeNowPlaying()
    var tabs: TabManager { shell.tabManager }

    init() async throws {
        shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-media"))
        media = MediaComponents(tabs: shell.tabManager, overlays: nil, nowPlaying: nowPlaying)
        media.install(in: shell.registry)
        await shell.tabManager.start()
    }

    func open(_ url: String, activate: Bool = true) async throws -> (SidebarItemID, FakeTab) {
        let id = try #require(await tabs.openTab(URL(string: url)!, activate: activate))
        return (id, try #require(tabs.liveTab(for: id) as? FakeTab))
    }

    /// Waits until TabManager has seen the tab's latest state.
    func settle(_ id: SidebarItemID, _ check: (TabState) -> Bool) async throws {
        for _ in 0..<100 {
            if let state = tabs.tabStates[id], check(state) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await media.tabsChanged()
    }
}

private func session(_ title: String, playing: Bool = true) -> MediaSessionInfo {
    MediaSessionInfo(title: title, artist: "Artist", album: "", artworkURL: nil, isPlaying: playing)
}

@MainActor
@Test func installsIntoRegistry() async throws {
    let harness = try await Harness()
    let registry = harness.shell.registry
    #expect(registry.sidebarSections.sections(in: .bottom).contains { $0.id == "media.card" })
    #expect(registry.settingsPanes.sections.contains { $0.id == "media" && $0.tab == .advanced })
    for id in ["media.pictureInPicture", "media.autoPiPSite", "media.playPause"] {
        #expect(registry.commands.command(id) != nil, "\(id)")
    }
    #expect(harness.tabs.eventHooks.mediaSessionChanged != nil)
    #expect(registry.shortcuts.conflicts.isEmpty)
    harness.tabs.stop()

    let plain = FeatureRegistry()
    plain.install(MediaFeature())
    #expect(plain.installedFeatureIDs == [MediaFeature.id])
}

// MARK: Media card and Now Playing

@MainActor
@Test func playingTabsFeedTheCardAndNowPlaying() async throws {
    let harness = try await Harness()
    let center = harness.media.center
    let (music, musicTab) = try await harness.open("https://music.example/")
    musicTab.simulateMedia(audible: true, videoPlaying: false, session: session("Song A"))
    try await harness.settle(music) { $0.isAudible }
    #expect(center.current?.id == music)
    #expect(center.current?.displayTitle == "Song A")
    #expect(harness.nowPlaying.published.last == NowPlayingInfo(title: "Song A", artist: "Artist", isPlaying: true))

    // A video in another tab started later becomes current while both play.
    let (video, videoTab) = try await harness.open("https://video.example/", activate: false)
    videoTab.simulateMedia(audible: true, videoPlaying: true)
    try await harness.settle(video) { $0.hasVideoPlaying }
    #expect(center.entries.count == 2)
    #expect(center.current?.id == video)

    // Media keys act on the current entry: pause runs the pause script.
    #expect(harness.nowPlaying.toggle?() == true)
    for _ in 0..<50 where videoTab.executedScripts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(videoTab.executedScripts.last?.script == MediaCenter.pauseScript)

    // Mute and closing.
    center.toggleMute(music)
    #expect(musicTab.state.isMuted)
    await harness.tabs.close(video)
    for _ in 0..<50 where center.entries[video] != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(center.entries[video] == nil)
    harness.tabs.stop()
}

@MainActor
@Test func pausedMediaStaysUntilTheTabLeavesTheSite() async throws {
    let harness = try await Harness()
    let center = harness.media.center
    let (id, tab) = try await harness.open("https://music.example/")
    tab.simulateMedia(audible: true, videoPlaying: false, session: session("Song"))
    try await harness.settle(id) { $0.isAudible }
    tab.simulateMedia(audible: false, videoPlaying: false, session: session("Song", playing: false))
    try await harness.settle(id) { !$0.isAudible }
    #expect(center.entries[id]?.isPlaying == false, "paused, still on the card")
    #expect(harness.nowPlaying.published.last??.isPlaying == false)

    tab.simulateMedia(audible: false, videoPlaying: false, session: nil)
    tab.load(URL(string: "https://elsewhere.example/")!)
    try await harness.settle(id) { $0.url?.host() == "elsewhere.example" }
    #expect(center.entries[id] == nil)
    #expect(harness.nowPlaying.published.last == .some(nil), "Now Playing cleared")
    harness.tabs.stop()
}

@MainActor
@Test func closedMediaStaysHiddenWhileTheTabStillSoundsAudible() async throws {
    let harness = try await Harness()
    let center = harness.media.center
    var exits: [Bool] = []
    harness.media.pip.setPictureInPicture = { _, enter in
        exits.append(enter)
        return true
    }
    let (id, tab) = try await harness.open("https://youtube.example/watch")
    tab.simulateMedia(audible: true, videoPlaying: true, session: session("Video"))
    try await harness.settle(id) { $0.hasVideoPlaying }
    #expect(center.current?.id == id)

    await harness.media.close(id)
    #expect(center.entries[id] == nil)
    #expect(exits.contains(false), "picture-in-picture exited")
    #expect(tab.executedScripts.last?.script == MediaCenter.pauseScript)

    // The paused session arrives and video stops, but audible lags for a couple of seconds.
    tab.simulateMedia(audible: true, videoPlaying: false, session: session("Video", playing: false))
    try await harness.settle(id) { !$0.hasVideoPlaying }
    await harness.media.tabsChanged()
    #expect(center.entries[id] == nil, "the paused session wins over the lagging audible flag")
    #expect(harness.nowPlaying.published.last == .some(nil), "Now Playing cleared")

    tab.simulateMedia(audible: false, videoPlaying: false, session: session("Video", playing: false))
    try await harness.settle(id) { !$0.isAudible }
    #expect(center.entries[id] == nil)

    // Playing again brings it back.
    tab.simulateMedia(audible: true, videoPlaying: true, session: session("Video"))
    try await harness.settle(id) { $0.hasVideoPlaying }
    #expect(center.current?.id == id)
    harness.tabs.stop()
}

/// MediaPlayer reads the artwork on a background queue; that used to crash the app.
@Test func artworkCanBeReadOffTheMainThread() async {
    let size = await Task.detached {
        let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { _ in true }
        return SystemNowPlaying.mediaArtwork(image).image(at: NSSize(width: 32, height: 32))?.size
    }.value
    #expect(size == NSSize(width: 32, height: 32))
}

// MARK: Picture in picture

@MainActor
@Test func leavingAPlayingVideoPopsItOutAndReturningPutsItBack() async throws {
    let harness = try await Harness()
    let pip = harness.media.pip
    var calls: [(String, Bool)] = []
    pip.setPictureInPicture = { tab, enter in
        calls.append((tab.state.url?.host() ?? "", enter))
        return true
    }
    let (video, videoTab) = try await harness.open("https://youtube.example/watch")
    videoTab.simulateMedia(audible: true, videoPlaying: true)
    try await harness.settle(video) { $0.hasVideoPlaying }
    let (other, _) = try await harness.open("https://docs.example/")
    await harness.media.tabsChanged()
    #expect(calls.map(\.0) == ["youtube.example"])
    #expect(calls.map(\.1) == [true])
    #expect(pip.poppedOut == [video])

    await harness.tabs.activate(video)
    await harness.media.tabsChanged()
    #expect(calls.last.map { $0.1 } == false, "returning ends it")
    #expect(pip.poppedOut.isEmpty)

    // Muted autoplay is skipped.
    calls.removeAll()
    videoTab.setMuted(true)
    try await harness.settle(video) { $0.isMuted }
    await harness.tabs.activate(other)
    await harness.media.tabsChanged()
    #expect(calls.isEmpty)

    // So are excepted sites and the global switch.
    videoTab.setMuted(false)
    try await harness.settle(video) { !$0.isMuted }
    #expect(pip.qualifies(videoTab.state))
    await pip.setException(true, for: "youtube.example")
    #expect(!pip.qualifies(videoTab.state))
    await pip.setException(false, for: "youtube.example")
    await pip.setEnabled(false)
    #expect(!pip.qualifies(videoTab.state))
    let saved = try await harness.shell.store.setting(AutoPictureInPicture.enabledKey, as: Bool.self)
    #expect(saved == false)
    harness.tabs.stop()
}

@MainActor
@Test func switchingAppsPopsTheActiveVideoOut() async throws {
    let harness = try await Harness()
    let pip = harness.media.pip
    var calls: [Bool] = []
    pip.setPictureInPicture = { _, enter in
        calls.append(enter)
        return true
    }
    let (video, videoTab) = try await harness.open("https://youtube.example/watch")
    await pip.leftBrowser()
    #expect(calls.isEmpty, "nothing is playing")
    await pip.returnedToBrowser()

    videoTab.simulateMedia(audible: true, videoPlaying: true)
    try await harness.settle(video) { $0.hasVideoPlaying }
    await pip.leftBrowser()
    await pip.leftBrowser()
    #expect(calls == [true])
    #expect(pip.poppedOut == [video])
    await pip.returnedToBrowser()
    await pip.returnedToBrowser()
    #expect(calls == [true, false])
    #expect(pip.poppedOut.isEmpty)

    // Popped out by leaving the app, then another tab opens: it stays out.
    await pip.leftBrowser()
    _ = try await harness.open("https://docs.example/")
    await harness.media.tabsChanged()
    await pip.returnedToBrowser()
    #expect(calls == [true, false, true])

    // Coming back before the page has finished popping out still puts it back.
    await harness.tabs.activate(video)
    await harness.media.tabsChanged()
    calls.removeAll()
    pip.setPictureInPicture = { [weak pip] _, enter in
        calls.append(enter)
        if enter { await pip?.returnedToBrowser() }
        return true
    }
    await pip.leftBrowser()
    #expect(calls == [true, false])
    #expect(pip.poppedOut.isEmpty)
    harness.tabs.stop()
}

@MainActor
@Test func floatingVideoGoesToTheNearestCorner() {
    // A second display, so the origin isn't zero. Free space is 800 x 600: a margin of 14.
    let screen = NSRect(x: 1000, y: 100, width: 1200, height: 800)
    func corner(_ x: CGFloat, _ y: CGFloat) -> NSRect {
        PictureInPictureCorners.cornerFrame(for: NSRect(x: x, y: y, width: 400, height: 200), in: screen)
    }
    let left: CGFloat = 1014, right: CGFloat = 1786, bottom: CGFloat = 114, top: CGFloat = 686
    func frame(_ x: CGFloat, _ y: CGFloat) -> NSRect { NSRect(x: x, y: y, width: 400, height: 200) }

    #expect(corner(1300, 300) == frame(left, bottom))
    #expect(corner(1500, 300) == frame(right, bottom))
    #expect(corner(1300, 500) == frame(left, top))
    #expect(corner(1500, 500) == frame(right, top))
    #expect(corner(1400, 400) == frame(right, top), "the exact middle still picks a corner")
    #expect(corner(900, 50) == frame(left, bottom), "partly off screen comes back")
    #expect(corner(right, top) == frame(right, top), "a window in its corner stays")
}

@MainActor
@Test func backToTabShowsTheVideosTab() async throws {
    let harness = try await Harness()
    let pip = harness.media.pip
    var calls: [Bool] = []
    pip.setPictureInPicture = { _, enter in
        calls.append(enter)
        return true
    }
    let (video, videoTab) = try await harness.open("https://youtube.example/watch")
    videoTab.simulateMedia(audible: true, videoPlaying: true)
    try await harness.settle(video) { $0.hasVideoPlaying }
    let videoSpace = harness.tabs.activeSpaceID

    // The video's tab is in another space by the time the button is clicked.
    let space = try await harness.shell.store.createSpace(name: "Other")
    await harness.tabs.switchToSpace(space.id)
    let (other, _) = try await harness.open("https://docs.example/")
    await harness.media.tabsChanged()
    #expect(pip.poppedOut == [video])

    videoTab.delegate?.tabDidRequestActivation(videoTab)
    for _ in 0..<100 where harness.tabs.activeItemID != video { try await Task.sleep(for: .milliseconds(10)) }
    await harness.media.tabsChanged()
    #expect(harness.tabs.activeItemID == video)
    #expect(harness.tabs.activeSpaceID == videoSpace)
    #expect(pip.poppedOut.isEmpty)
    #expect(calls == [true], "the window already closed; nothing left to exit")

    // Leaving again pops it out as before.
    await harness.tabs.activate(other)
    await harness.media.tabsChanged()
    #expect(calls == [true, true])
    #expect(pip.poppedOut == [video])
    harness.tabs.stop()
}

@MainActor
@Test func clickingTheFloatingTitleEndsPictureInPictureAndShowsTheTab() async throws {
    let harness = try await Harness()
    let (video, videoTab) = try await harness.open("https://youtube.example/watch")
    videoTab.simulateMedia(audible: true, videoPlaying: true)
    try await harness.settle(video) { $0.hasVideoPlaying }
    let videoSpace = harness.tabs.activeSpaceID

    let space = try await harness.shell.store.createSpace(name: "Other")
    await harness.tabs.switchToSpace(space.id)
    _ = try await harness.open("https://docs.example/")

    await harness.media.openFromPictureInPicture(video, shell: harness.shell)
    #expect(harness.tabs.activeItemID == video)
    #expect(harness.tabs.activeSpaceID == videoSpace)
    let exit = videoTab.executedScripts.first { $0.script == AutoPictureInPicture.exitScript }
    #expect(exit?.userGesture == true)
    harness.tabs.stop()
}

// MARK: Developer mode

@Test func localSitesAreRecognised() {
    let locals = ["http://localhost:3000/", "http://127.0.0.1:8080/x", "http://myapp.local/", "http://[::1]:5173/"]
    for local in locals + ["https://app.localhost/"] {
        #expect(DevToolbarModel.isLocal(URL(string: local)), "\(local)")
    }
    for remote in ["https://example.com/", "file:///tmp/a.html", "https://localhost.example.com/"] {
        #expect(!DevToolbarModel.isLocal(URL(string: remote)), "\(remote)")
    }
    #expect(DevToolbarModel.port(of: URL(string: "http://localhost:3000/")) == ":3000")
    #expect(DevToolbarModel.port(of: URL(string: "https://x.local/")) == ":443")
}

@MainActor
@Test func devToolbarCountsConsoleErrorsAndClearsSiteData() async throws {
    let harness = try await Harness()
    let toolbar = harness.media.devToolbar
    let (id, tab) = try await harness.open("http://localhost:3000/")
    try await harness.settle(id) { $0.url != nil }
    #expect(!toolbar.isShowing, "off by default")
    await toolbar.setEnabled(true)
    #expect(toolbar.isShowing)
    tab.simulateConsole("Uncaught TypeError: x is undefined", level: .error)
    tab.simulateConsole("just info")
    tab.simulateConsole("another", level: .error)
    #expect(toolbar.errorCount(for: tab) == 2)
    #expect(toolbar.lastError[tab.id] == "another")

    _ = await tab.profile.cookies.setCookie(EngineCookie(name: "session", value: "1", domain: "localhost"),
                                            for: URL(string: "http://localhost:3000/")!)
    await toolbar.clearSiteData()
    #expect(await tab.profile.cookies.cookies(for: URL(string: "http://localhost:3000/")).isEmpty)
    #expect(tab.executedScripts.contains { $0.script == DevToolbarModel.clearStorageScript })
    #expect(toolbar.errorCount(for: tab) == 0)

    toolbar.showDevTools()
    #expect(tab.devToolsShown == 1)

    // A remote page hides it.
    let (remote, _) = try await harness.open("https://example.com/")
    try await harness.settle(remote) { $0.url != nil }
    #expect(!toolbar.isShowing)
    await toolbar.setEnabled(false)
    await harness.tabs.activate(id)
    await harness.media.tabsChanged()
    #expect(!toolbar.isShowing, "turned off in settings")
    harness.tabs.stop()
}
