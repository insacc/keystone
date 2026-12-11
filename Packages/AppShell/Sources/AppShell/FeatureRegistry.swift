/// A feature module's entry point.
///
/// Each feature package exposes one type conforming to this protocol. The app
/// target installs it into a `FeatureRegistry` at launch; the feature then hooks
/// itself into AppShell's registries from `register(in:)`. More registries
/// (commands, sidebar sections, settings panes, ...) are added to AppShell as the
/// phases that need them land.
@MainActor
public protocol KeystoneFeature {
    /// Stable identifier, unique across features, e.g. "sidebar".
    static var id: String { get }

    /// Called once at launch. Register commands, views and observers here.
    func register(in registry: FeatureRegistry)
}

/// The set of installed features, in install order.
@MainActor
public final class FeatureRegistry {
    public private(set) var installedFeatureIDs: [String] = []

    public init() {}

    /// Installs a feature. Installing the same feature twice is a programmer error.
    public func install(_ feature: some KeystoneFeature) {
        let id = type(of: feature).id
        precondition(!installedFeatureIDs.contains(id), "Feature '\(id)' installed twice")
        installedFeatureIDs.append(id)
        feature.register(in: self)
    }

    public func isInstalled(_ id: String) -> Bool {
        installedFeatureIDs.contains(id)
    }
}
