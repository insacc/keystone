import AppShell

/// Import spaces, pinned tabs, bookmarks and history from Arc and Chrome. Built in Phase 15.
@MainActor
public struct ImportersFeature: KeystoneFeature {
    public static let id = "importers"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
