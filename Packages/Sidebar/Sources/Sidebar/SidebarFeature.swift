import AppShell

/// Vertical tab sidebar: pinned and today tabs, folders, drag and drop. Built in Phase 5.
@MainActor
public struct SidebarFeature: KeystoneFeature {
    public static let id = "sidebar"

    public init() {}

    public func register(in registry: FeatureRegistry) {}
}
