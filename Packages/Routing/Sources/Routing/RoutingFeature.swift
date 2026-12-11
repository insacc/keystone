import AppShell

/// Air Traffic Control: rules that route opened links to a chosen space or window. Built in Phase 16.
@MainActor
public struct RoutingFeature: KeystoneFeature {
    public static let id = "routing"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
