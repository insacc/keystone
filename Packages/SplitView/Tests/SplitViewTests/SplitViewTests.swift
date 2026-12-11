import AppShell
@testable import SplitView
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(SplitViewFeature())
    #expect(registry.installedFeatureIDs == [SplitViewFeature.id])
}
