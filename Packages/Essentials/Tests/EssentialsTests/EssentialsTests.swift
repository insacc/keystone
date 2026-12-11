import AppShell
@testable import Essentials
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(EssentialsFeature())
    #expect(registry.installedFeatureIDs == [EssentialsFeature.id])
}
