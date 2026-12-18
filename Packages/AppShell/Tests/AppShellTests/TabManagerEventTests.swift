import AppKit
@testable import AppShell
import EngineKit
import Foundation
import Testing

@MainActor
@Test func eventHooksTakeOverPageEvents() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let id = try #require(await harness.tabs.openTab(siteA))
    let tab = try #require(harness.fake(id))
    var fullscreen: [Bool] = []
    harness.tabs.eventHooks.fullscreenChanged = { _, isFullscreen in fullscreen.append(isFullscreen) }
    harness.tabs.eventHooks.permission = { _, request in request.kinds.contains(.camera) ? .allow : nil }
    let marker = NSMenu(title: "hooked")
    harness.tabs.eventHooks.contextMenu = { _, _ in marker }
    let destination = URL(fileURLWithPath: "/tmp/hooked.bin")
    harness.tabs.eventHooks.downloadDestination = { _, _ in destination }
    var updates = 0
    harness.tabs.eventHooks.downloadUpdated = { _, _ in updates += 1 }

    var sessions: [String?] = []
    harness.tabs.eventHooks.mediaSessionChanged = { _, session in sessions.append(session?.title) }
    var console: [String] = []
    harness.tabs.eventHooks.consoleMessage = { _, message in console.append(message.message) }
    tab.simulateMedia(audible: true, videoPlaying: false,
                      session: MediaSessionInfo(title: "Song", artist: "", album: "", artworkURL: nil, isPlaying: true))
    tab.simulateMedia(audible: false, videoPlaying: false, session: nil)
    #expect(sessions == ["Song", nil])
    tab.simulateConsole("boom", level: .error)
    #expect(console == ["boom"])

    tab.simulateFullscreen(true)
    #expect(fullscreen == [true])
    #expect(await tab.simulatePermissionRequest(origin: "https://a.example", kinds: [.camera]) == .allow)
    #expect(tab.simulateContextMenu(ContextMenuParams(location: .zero)) === marker)
    let download = tab.simulateDownload(url: URL(string: "https://a.example/f.bin")!, suggestedFileName: "f.bin")
    #expect(download.destination == destination)
    download.simulateProgress(500)
    #expect(updates >= 1)
    harness.tabs.stop()
}

@MainActor
@Test func activeTabStateFollowsNavigationInTheSameTab() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    #expect(harness.tabs.activeTabState == nil)
    let background = try #require(await harness.tabs.openTab(siteA))
    let active = try #require(await harness.tabs.openTab(siteA))
    await settle()
    #expect(harness.tabs.activeTabState?.url == siteA)

    await confirmation("a same-tab navigation invalidates the views reading the state") { changed in
        withObservationTracking {
            _ = harness.tabs.activeTabState
        } onChange: {
            changed()
        }
        harness.fake(active)?.load(siteB)
        await settle()
    }
    #expect(harness.tabs.activeTabState?.url == siteB)

    harness.fake(background)?.load(siteC)
    await settle()
    #expect(harness.tabs.activeTabState?.url == siteB, "another tab's navigation does not show")

    await harness.tabs.activate(background)
    #expect(harness.tabs.activeTabState?.url == siteC)
    harness.tabs.stop()
}
