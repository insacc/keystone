import Foundation

/// Keystone's data and state layer: profiles, spaces, sidebar items, favorites,
/// history, archive, routing rules, settings and window state, persisted in
/// SQLite. Start with `BrowserStore`.
public enum BrowserCore {
    /// Version of the on-disk schema: the number of migrations applied by this build.
    public static var schemaVersion: Int { Schema.migrationNames.count }
}
