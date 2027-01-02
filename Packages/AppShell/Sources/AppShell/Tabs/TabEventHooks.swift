import AppKit
import EngineKit

/// Lets a feature take over page events that AppShell handles with simple
/// stand-ins (context menus, permission prompts, downloads, full screen), or
/// observe page events AppShell ignores (media sessions, console messages).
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
    /// The page's media session (title, artist, artwork, playing) changed or ended (nil).
    public var mediaSessionChanged: ((any EngineTab, MediaSessionInfo?) -> Void)?
    /// The user asked to see this tab from outside its page (picture-in-picture's "Back to tab").
    public var activationRequested: ((any EngineTab) -> Void)?
    /// A console message from the page.
    public var consoleMessage: ((any EngineTab, ConsoleMessage) -> Void)?
    /// A page asked for a new tab (link with target=_blank, ⌘-click). Return
    /// true when the feature opened it itself (Air Traffic Control routing it
    /// to another space); false lets AppShell open it next to the opener.
    public var newTab: ((URL, any EngineTab, NewTabDisposition) -> Bool)?
    /// A click asked for a new tab (target=_blank, ⇧-click) and `newTab` did not
    /// take it. Return true when the feature showed the page itself (Peek);
    /// false lets AppShell open the tab.
    public var peek: ((URL, any EngineTab, NewTabDisposition) -> Bool)?
    /// Decides a navigation (Peek). nil from the hook means allow.
    public var shouldNavigate: ((any EngineTab, NavigationRequest) -> NavigationDecision?)?
    /// A live tab closed for good (engine side).
    public var tabClosed: ((any EngineTab) -> Void)?

    public init() {}

    /// Lets go of every feature that took over an event.
    func removeAll() {
        contextMenu = nil
        permission = nil
        downloadDestination = nil
        downloadUpdated = nil
        fullscreenChanged = nil
        mediaSessionChanged = nil
        activationRequested = nil
        consoleMessage = nil
        newTab = nil
        peek = nil
        shouldNavigate = nil
        tabClosed = nil
    }
}
