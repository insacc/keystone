import AppShell
@testable import CommandBar
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(CommandBarFeature())
    #expect(registry.installedFeatureIDs == [CommandBarFeature.id])
}
