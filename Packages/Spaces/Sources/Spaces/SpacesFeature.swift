import AppShell

/// Spaces and profiles: switching, per-space tabs, profile isolation. Built in Phase 7.
@MainActor
public struct SpacesFeature: KeystoneFeature {
    public static let id = "spaces"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
