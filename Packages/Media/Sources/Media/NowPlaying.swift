import AppKit
import BrowserCore
import MediaPlayer

/// What Now Playing shows.
struct NowPlayingInfo: Equatable {
    var title: String
    var artist: String
    var isPlaying: Bool
}

/// Publishes to macOS Now Playing and receives media keys / Control Center commands.
@MainActor
protocol NowPlayingPublisher: AnyObject {
    func publish(_ info: NowPlayingInfo?, artwork: NSImage?)
    /// Installs handlers for play, pause, toggle (true when handled).
    func setHandlers(play: @escaping () -> Bool, pause: @escaping () -> Bool, toggle: @escaping () -> Bool)
}

@MainActor
final class SystemNowPlaying: NowPlayingPublisher {
    private var targets: [Any] = []

    func publish(_ info: NowPlayingInfo?, artwork: NSImage?) {
        let center = MPNowPlayingInfoCenter.default()
        guard let info else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var values: [String: Any] = [
            MPMediaItemPropertyTitle: info.title,
            MPMediaItemPropertyArtist: info.artist,
            MPNowPlayingInfoPropertyPlaybackRate: info.isPlaying ? 1.0 : 0.0,
        ]
        if let artwork {
            values[MPMediaItemPropertyArtwork] = Self.mediaArtwork(artwork)
        }
        center.nowPlayingInfo = values
        center.playbackState = info.isPlaying ? .playing : .paused
    }

    /// MediaPlayer calls the artwork handler on its own background queue
    /// (`MPNowPlayingInfoCenter`'s accessQueue). A closure made in a main-actor method
    /// would inherit `@MainActor` isolation and trap there (Swift 6's runtime isolation
    /// check), so it is made outside the actor.
    nonisolated static func mediaArtwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    func setHandlers(play: @escaping () -> Bool, pause: @escaping () -> Bool, toggle: @escaping () -> Bool) {
        let commands = MPRemoteCommandCenter.shared()
        for target in targets {
            commands.playCommand.removeTarget(target)
            commands.pauseCommand.removeTarget(target)
            commands.togglePlayPauseCommand.removeTarget(target)
        }
        let wrap = { (handler: @escaping () -> Bool) in
            { (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
                MainActor.assumeIsolated { handler() } ? .success : .noActionableNowPlayingItem
            }
        }
        targets = [
            commands.playCommand.addTarget(handler: wrap(play)),
            commands.pauseCommand.addTarget(handler: wrap(pause)),
            commands.togglePlayPauseCommand.addTarget(handler: wrap(toggle)),
        ]
        // REQUEST: docs/requests/17-media.md (media session actions). Pages' own
        // next/previous handlers are not reachable through EngineKit yet.
        commands.nextTrackCommand.isEnabled = false
        commands.previousTrackCommand.isEnabled = false
    }
}

/// Keeps Now Playing in step with MediaCenter and routes system commands to it.
@MainActor
final class NowPlayingBridge {
    private let media: MediaCenter
    private let publisher: NowPlayingPublisher
    private var published: NowPlayingInfo?
    private var artworkCache: [URL: NSImage] = [:]
    var fetchArtwork: (URL) async -> NSImage? = { url in
        guard let (data, _) = try? await URLSession(configuration: .ephemeral).data(from: url) else { return nil }
        return NSImage(data: data)
    }

    init(media: MediaCenter, publisher: NowPlayingPublisher) {
        self.media = media
        self.publisher = publisher
        publisher.setHandlers(
            play: { [weak media] in Self.act(media) { await $0.play($1) } },
            pause: { [weak media] in Self.act(media) { await $0.pause($1) } },
            toggle: { [weak media] in Self.act(media) { await $0.togglePlay($1) } })
    }

    private static func act(_ media: MediaCenter?,
                            _ action: @escaping @MainActor (MediaCenter, SidebarItemID) async -> Void) -> Bool {
        guard let media, let id = media.current?.id else { return false }
        Task { await action(media, id) }
        return true
    }

    func update() {
        let entry = media.current
        let info = entry.map {
            NowPlayingInfo(title: $0.displayTitle, artist: $0.artist.isEmpty ? $0.pageTitle : $0.artist,
                           isPlaying: $0.isPlaying)
        }
        guard info != published else { return }
        published = info
        let artwork = entry?.artworkURL.flatMap { artworkCache[$0] } ?? entry?.faviconData.flatMap(NSImage.init(data:))
        publisher.publish(info, artwork: artwork)
        if let url = entry?.artworkURL, artworkCache[url] == nil {
            Task {
                guard let image = await fetchArtwork(url) else { return }
                artworkCache[url] = image
                if media.current?.artworkURL == url { publisher.publish(published, artwork: image) }
            }
        }
    }
}
