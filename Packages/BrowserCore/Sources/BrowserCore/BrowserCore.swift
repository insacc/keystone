import Foundation

/// Keystone's data and state layer (tabs, spaces, profiles, history, archive).
///
/// Phase 4 builds the model and its GRDB/SQLite persistence. Until then this
/// module only exists so other modules can depend on it.
public enum BrowserCore {
    /// Version of the on-disk schema. Phase 4 starts migrations at 1.
    public static let schemaVersion = 0
}
