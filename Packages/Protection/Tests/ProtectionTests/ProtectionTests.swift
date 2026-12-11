import AppShell
@testable import Protection
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(ProtectionFeature())
    #expect(registry.installedFeatureIDs == [ProtectionFeature.id])
}
