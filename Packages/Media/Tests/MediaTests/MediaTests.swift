import AppShell
@testable import Media
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(MediaFeature())
    #expect(registry.installedFeatureIDs == [MediaFeature.id])
}
