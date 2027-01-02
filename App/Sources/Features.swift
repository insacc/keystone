import AppShell
import Archive
import CommandBar
import Essentials
import Extras
import Foundation
import Importers
import Media
import Protection
import QuickWindow
import Routing
import Sidebar
import Spaces
import SplitView
import Theming

/// The composition root: the one place that knows every feature module.
///
/// Feature modules depend on AppShell, so AppShell cannot import them back; the
/// app target installs them instead. Adding a feature is one import plus one line
/// here. Features plug into AppShell's registries from their own `register(in:)`.
@MainActor
struct AppFeatures {
    /// Kept: an incognito session shares the normal one's request filter.
    private let protection: ProtectionFeature

    init(dataDirectory: URL) {
        protection = ProtectionFeature(dataDirectory: dataDirectory)
    }

    func install(into registry: FeatureRegistry) {
        registry.install(SidebarFeature())
        registry.install(CommandBarFeature())
        registry.install(SpacesFeature())
        registry.install(ArchiveFeature())
        registry.install(EssentialsFeature())
        registry.install(SplitViewFeature())
        registry.install(QuickWindowFeature())
        registry.install(ThemingFeature())
        registry.install(protection)
        registry.install(ImportersFeature())
        registry.install(RoutingFeature())
        registry.install(MediaFeature())
        registry.install(ExtrasFeature())
    }

    /// The features of an incognito session, which must keep everything in its own store.
    func installIncognito(into registry: FeatureRegistry) {
        registry.install(SidebarFeature())
        registry.install(CommandBarFeature())
        registry.install(EssentialsFeature())
        registry.install(SplitViewFeature())
        registry.install(protection)
    }

    /// Commands that act on the normal session when run from an incognito window.
    static let sharedCommandIDs = [
        "app.settings",
        "app.quit",
        "app.checkForUpdates",
        "window.new",
        "window.newIncognito",
        "quickWindow.new",
    ]
}
