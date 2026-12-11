import AppShell

/// Split View: several tabs side by side in one window. Built in Phase 10.
@MainActor
public struct SplitViewFeature: KeystoneFeature {
    public static let id = "split-view"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
