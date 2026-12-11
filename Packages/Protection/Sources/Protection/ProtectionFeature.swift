import AppShell

/// Ad and tracker blocking, extensions, per-site controls. Built in Phase 14.
@MainActor
public struct ProtectionFeature: KeystoneFeature {
    public static let id = "protection"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
