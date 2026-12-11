import AppShell
@testable import LittleArc
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(LittleArcFeature())
    #expect(registry.installedFeatureIDs == [LittleArcFeature.id])
}
