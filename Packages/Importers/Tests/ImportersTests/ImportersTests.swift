import AppShell
@testable import Importers
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(ImportersFeature())
    #expect(registry.installedFeatureIDs == [ImportersFeature.id])
}
