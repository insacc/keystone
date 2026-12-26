import EngineKit
@testable import Media
import Testing

private func session(_ title: String, playing: Bool = true) -> MediaSessionInfo {
    MediaSessionInfo(title: title, artist: "Artist", album: "", artworkURL: nil, isPlaying: playing)
}

/// Muted looping hero videos (landing pages) are decoration, not media.
@MainActor
@Test func silentVideoWithoutSessionDoesNotShowTheCard() async throws {
    let harness = try await Harness()
    let center = harness.media.center
    let (hero, heroTab) = try await harness.open("https://hero.example/")
    heroTab.simulateMedia(audible: false, videoPlaying: true)
    try await harness.settle(hero) { $0.hasVideoPlaying }
    #expect(center.entries[hero] == nil)
    #expect(center.current == nil)

    // Music in another tab is the only entry.
    let (music, musicTab) = try await harness.open("https://music.example/", activate: false)
    musicTab.simulateMedia(audible: true, videoPlaying: false)
    try await harness.settle(music) { $0.isAudible }
    #expect(Array(center.entries.keys) == [music])
    #expect(center.current?.id == music)

    // Unmuting the page's video brings its card.
    heroTab.simulateMedia(audible: true, videoPlaying: true)
    try await harness.settle(hero) { $0.isAudible }
    #expect(center.entries[hero]?.isPlaying == true)
    #expect(center.entries[hero]?.hasVideo == true)
    harness.tabs.stop()
}

@MainActor
@Test func silentVideoWithSessionShowsTheCard() async throws {
    let harness = try await Harness()
    let center = harness.media.center
    let (id, tab) = try await harness.open("https://video.example/watch")
    tab.simulateMedia(audible: false, videoPlaying: true, session: session("Clip"))
    try await harness.settle(id) { $0.hasVideoPlaying }
    #expect(center.current?.id == id)
    #expect(center.current?.displayTitle == "Clip")
    harness.tabs.stop()
}

@MainActor
@Test func mutingAPlayingVideoInThePageKeepsItsCard() async throws {
    let harness = try await Harness()
    let center = harness.media.center
    let (id, tab) = try await harness.open("https://video.example/watch")
    tab.simulateMedia(audible: true, videoPlaying: true)
    try await harness.settle(id) { $0.isAudible }
    #expect(center.entries[id]?.isPlaying == true)

    tab.simulateMedia(audible: false, videoPlaying: true)
    try await harness.settle(id) { !$0.isAudible }
    #expect(center.entries[id]?.isPlaying == true, "still shows Pause")
    harness.tabs.stop()
}

@MainActor
@Test func dismissedTabStaysHiddenForASilentVideo() async throws {
    let harness = try await Harness()
    let center = harness.media.center
    let (id, tab) = try await harness.open("https://video.example/watch")
    tab.simulateMedia(audible: true, videoPlaying: true)
    try await harness.settle(id) { $0.isAudible }
    await harness.media.close(id)
    #expect(center.entries[id] == nil)

    tab.simulateMedia(audible: false, videoPlaying: false)
    try await harness.settle(id) { !$0.hasVideoPlaying }
    tab.simulateMedia(audible: false, videoPlaying: true)
    try await harness.settle(id) { $0.hasVideoPlaying }
    #expect(center.entries[id] == nil)
    harness.tabs.stop()
}
