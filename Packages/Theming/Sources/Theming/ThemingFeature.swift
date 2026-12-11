import AppShell

/// Per-space themes: colour picker, gradients, grain, light/dark. Built in Phase 13.
@MainActor
public struct ThemingFeature: KeystoneFeature {
    public static let id = "theming"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
