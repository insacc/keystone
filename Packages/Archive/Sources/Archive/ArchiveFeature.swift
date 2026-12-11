import AppShell

/// Auto-archive of idle tabs and the archive browser. Built in Phase 8.
@MainActor
public struct ArchiveFeature: KeystoneFeature {
    public static let id = "archive"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
