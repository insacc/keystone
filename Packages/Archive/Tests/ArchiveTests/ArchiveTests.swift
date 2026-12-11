import AppShell
@testable import Archive
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(ArchiveFeature())
    #expect(registry.installedFeatureIDs == [ArchiveFeature.id])
}
