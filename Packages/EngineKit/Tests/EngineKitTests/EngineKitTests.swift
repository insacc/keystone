@testable import EngineKit
import Testing

@MainActor
@Test func placeholderEngineDescribesItself() {
    let engine: any WebEngine = PlaceholderEngine()
    #expect(!engine.versionDescription.isEmpty)
}
