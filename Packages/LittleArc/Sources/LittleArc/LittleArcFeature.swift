import AppShell

/// Little Arc (lightweight window for external links), Peek previews, default-browser handling. Built in Phase 11.
@MainActor
public struct LittleArcFeature: KeystoneFeature {
    public static let id = "little-arc"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
