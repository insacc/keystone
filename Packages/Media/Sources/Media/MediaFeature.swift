import AppShell

/// Picture in Picture, media controls in the sidebar, now-playing integration. Built in Phase 17.
@MainActor
public struct MediaFeature: KeystoneFeature {
    public static let id = "media"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
