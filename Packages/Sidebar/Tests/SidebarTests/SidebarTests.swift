import AppShell
@testable import Sidebar
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(SidebarFeature())
    #expect(registry.installedFeatureIDs == [SidebarFeature.id])
}
