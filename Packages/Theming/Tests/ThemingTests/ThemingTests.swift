import AppShell
import Testing
@testable import Theming

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(ThemingFeature())
    #expect(registry.installedFeatureIDs == [ThemingFeature.id])
}
