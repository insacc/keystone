import AppKit
import EngineKit

/// Lets a feature take over page events that AppShell handles with simple
/// stand-ins: context menus, permission prompts, downloads, full screen.
/// Set from a feature's `register(in:)` through `registry.shell?.tabManager.eventHooks`.
@MainActor
public final class TabEventHooks {
    /// Builds the page's context menu. Return nil to fall back to AppShell's menu.
    public var contextMenu: ((any EngineTab, ContextMenuParams) -> NSMenu?)?
    /// Decides a permission request (nil from the hook means "ask the default prompt").
    public var permission: (@MainActor (any EngineTab, PermissionRequest) async -> PermissionDecision?)?
    /// Where a download goes; nil cancels it.
    public var downloadDestination: ((any EngineTab, any EngineDownload) -> URL?)?
    /// Progress and completion of a download.
    public var downloadUpdated: ((any EngineTab, any EngineDownload) -> Void)?
    /// The page entered or left HTML5 full screen.
    public var fullscreenChanged: ((any EngineTab, Bool) -> Void)?

    public init() {}
}
