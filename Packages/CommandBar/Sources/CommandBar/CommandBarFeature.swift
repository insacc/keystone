import AppShell

/// Command bar (new tab, URL entry, actions) and history search. Built in Phase 6.
@MainActor
public struct CommandBarFeature: KeystoneFeature {
    public static let id = "command-bar"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
