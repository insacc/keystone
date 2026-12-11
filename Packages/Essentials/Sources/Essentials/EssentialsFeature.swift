import AppShell

/// Browser essentials (find, zoom, downloads, print, permissions UI) and keyboard shortcuts. Built in Phase 9.
@MainActor
public struct EssentialsFeature: KeystoneFeature {
    public static let id = "essentials"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
