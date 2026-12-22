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
func installFeatures(into registry: FeatureRegistry, dataDirectory: URL) {
    registry.install(SidebarFeature())
    registry.install(CommandBarFeature())
    registry.install(SpacesFeature())
    registry.install(ArchiveFeature())
    registry.install(EssentialsFeature())
    registry.install(SplitViewFeature())
    registry.install(QuickWindowFeature())
    registry.install(ThemingFeature())
    registry.install(ProtectionFeature(dataDirectory: dataDirectory))
    registry.install(ImportersFeature())
    registry.install(RoutingFeature())
    registry.install(MediaFeature())
    registry.install(ExtrasFeature())
}
