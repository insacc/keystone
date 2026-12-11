import AppShell
@testable import Extras
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(ExtrasFeature())
    #expect(registry.installedFeatureIDs == [ExtrasFeature.id])
}
