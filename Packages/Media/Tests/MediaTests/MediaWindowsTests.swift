import AppShell
import BrowserCore
import EngineKit
@testable import Media
import Testing

/// Focusing another window leaves the video on screen in its own: nothing to pop out.
@MainActor
@Test func focusingAnotherWindowDoesNotPopTheVideoOut() async throws {
    let harness = try await Harness()
    var calls = 0
    harness.media.pip.setPictureInPicture = { _, _ in
        calls += 1
        return true
    }
    let (video, videoTab) = try await harness.open("https://youtube.example/watch")
    videoTab.simulateMedia(audible: true, videoPlaying: true)
    try await harness.settle(video) { $0.hasVideoPlaying }
    let first = harness.tabs.currentSession
    harness.tabs.makeCurrent(await harness.tabs.makeSession(showing: harness.tabs.activeSpaceID))
    await harness.media.tabsChanged()
    #expect(calls == 0)

    // Leaving it in its own window still does.
    harness.tabs.makeCurrent(first)
    await harness.media.tabsChanged()
    _ = try await harness.open("https://docs.example/")
    await harness.media.tabsChanged()
    #expect(calls == 1)
    harness.tabs.stop()
}
