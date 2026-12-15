import AppKit
import AppShell
import Sparkle

/// Auto-update through Sparkle, for Release builds: the feed (Info.plist's
/// SUFeedURL) is set only in Release, so development builds never replace
/// themselves. Updates are checked every few hours, downloaded in the
/// background and installed when Keystone quits; each one must carry the
/// EdDSA signature matching SUPublicEDKey (scripts/release.sh signs them).
@MainActor
final class Updates {
    private let controller: SPUStandardUpdaterController

    /// Starts the updater and adds "Check for Updates…" to the app menu, or
    /// returns nil when this build has no feed (Debug) or runs the UI tour.
    static func start(in registry: FeatureRegistry) -> Updates? {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty,
              UITour.folder == nil else { return nil }
        return Updates(registry: registry)
    }

    private init(registry: FeatureRegistry) {
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil,
                                                      userDriverDelegate: nil)
        self.controller = controller
        registry.commands.register(Command(id: "app.checkForUpdates", title: "Check for Updates\u{2026}",
                                           keywords: ["update", "version", "upgrade"], menu: .app,
                                           isEnabled: { controller.updater.canCheckForUpdates },
                                           action: { controller.checkForUpdates(nil) }))
    }
}
