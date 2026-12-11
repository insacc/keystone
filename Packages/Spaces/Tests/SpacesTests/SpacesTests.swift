import AppShell
@testable import Spaces
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(SpacesFeature())
    #expect(registry.installedFeatureIDs == [SpacesFeature.id])
}
