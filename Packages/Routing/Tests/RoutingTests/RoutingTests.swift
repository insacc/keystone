import AppShell
@testable import Routing
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(RoutingFeature())
    #expect(registry.installedFeatureIDs == [RoutingFeature.id])
}
