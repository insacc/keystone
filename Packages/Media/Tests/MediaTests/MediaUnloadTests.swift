import EngineKit
@testable import Media
import Testing

private func session(_ title: String, playing: Bool = true) -> MediaSessionInfo {
    MediaSessionInfo(title: title, artist: "Artist", album: "", artworkURL: nil, isPlaying: playing)
}

@MainActor
@Test func unloadingATabRemovesItsPausedMedia() async throws {
    let harness = try await Harness()
    let center = harness.media.center
    let (music, musicTab) = try await harness.open("https://music.example/")
    musicTab.simulateMedia(audible: true, videoPlaying: false, session: session("Song"))
    try await harness.settle(music) { $0.isAudible }
    let (video, videoTab) = try await harness.open("https://video.example/watch", activate: false)
    videoTab.simulateMedia(audible: true, videoPlaying: true, session: session("Video"))
    try await harness.settle(video) { $0.hasVideoPlaying }
    videoTab.simulateMedia(audible: false, videoPlaying: false, session: session("Video", playing: false))
    try await harness.settle(video) { !$0.hasVideoPlaying }
    #expect(center.entries[video]?.isPlaying == false, "paused, still on the card")

    // Unloaded in the background: the card falls back to the other tab.
    videoTab.unload()
    try await harness.settle(video) { $0.isUnloaded }
    #expect(center.entries[video] == nil)
    #expect(center.current?.id == music)

    // Restoring the tab doesn't bring the card back until it plays again.
    videoTab.restore()
    try await harness.settle(video) { !$0.isUnloaded }
    #expect(center.entries[video] == nil)
    videoTab.simulateMedia(audible: true, videoPlaying: true, session: session("Video"))
    try await harness.settle(video) { $0.hasVideoPlaying }
    #expect(center.current?.id == video)

    // With nothing else playing, unloading clears Now Playing.
    await harness.tabs.close(music)
    for _ in 0..<50 where center.entries[music] != nil { try await Task.sleep(for: .milliseconds(10)) }
    videoTab.simulateMedia(audible: false, videoPlaying: false, session: session("Video", playing: false))
    try await harness.settle(video) { !$0.hasVideoPlaying }
    videoTab.unload()
    try await harness.settle(video) { $0.isUnloaded }
    #expect(center.current == nil)
    #expect(harness.nowPlaying.published.last == .some(nil), "Now Playing cleared")
    harness.tabs.stop()
}
