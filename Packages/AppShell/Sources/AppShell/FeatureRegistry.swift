import AppKit
import BrowserCore

/// A feature module's entry point.
///
/// Each feature package exposes one type conforming to this protocol. The app
/// target installs it into a `FeatureRegistry` at launch; the feature then hooks
/// itself into AppShell's registries from `register(in:)`.
@MainActor
public protocol KeystoneFeature {
    /// Stable identifier, unique across features, e.g. "sidebar".
    static var id: String { get }

    /// Called once at launch. Register commands, views and observers here.
    func register(in registry: FeatureRegistry)
}

/// The installed features plus every registry they plug into.
///
/// ```swift
/// public func register(in registry: FeatureRegistry) {
///     registry.commands.register(Command(id: "archive.show", title: "Show Archive", menu: .history) { … })
///     registry.sidebarSections.register(SidebarSection(id: "archive", placement: .bottomBar) { ArchiveButton() })
///     registry.settingsPanes.register(SettingsSection(id: "archive", tab: .profiles, title: "Auto-Archive") { … })
/// }
/// ```
///
/// `shell` (the window, TabManager, BrowserStore, overlays) is set before
/// features are installed in the app; it is nil in unit tests that do not need it.
@MainActor
public final class FeatureRegistry {
    public private(set) var installedFeatureIDs: [String] = []

    public let commands: CommandRegistry
    public let shortcuts: ShortcutRegistry
    public let settingsPanes = SettingsPaneRegistry()
    public let sidebarSections = SidebarSectionRegistry()
    public let sidebarContent = SidebarContentRegistry()
    /// Controls inside the URL bar; whichever module draws the URL bar shows them.
    public let urlBarAccessories = URLBarAccessoryRegistry()
    /// Extra command bar results (e.g. archived tabs); the command bar shows them.
    public let commandBarProviders = CommandBarProviderRegistry()
    /// The Library's sections (Downloads, Notes, Spaces, Archived Tabs), shown in the sidebar.
    public let library = LibraryRegistry()
    /// Extra entries for the sidebar's context menu.
    public let sidebarItemMenu = SidebarItemMenuRegistry()
    /// Replaces the page area for an active item, e.g. a split showing several
    /// tabs; nil (or a nil result) shows the active tab alone. Read inside
    /// observation tracking, so observable state it uses refreshes the page.
    public var pageContent: (@MainActor (SidebarItemID) -> NSView?)?
    /// Where links from other apps open (Quick Window, Air Traffic Control).
    public let externalLinks = ExternalLinkRouter()
    /// The theme picker inside the space sheet (Theming).
    public var spaceThemeEditor: SpaceThemeEditor?
    public let overlays: OverlayHost

    /// The running app's shell (nil in tests that only exercise registration).
    public internal(set) weak var shell: Shell?

    public init(overlays: OverlayHost = OverlayHost()) {
        let commands = CommandRegistry()
        self.commands = commands
        shortcuts = ShortcutRegistry(commands: commands)
        self.overlays = overlays
    }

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

    /// Objects features own for the registry's lifetime (their components).
    private var owned: [AnyObject] = []

    /// Keeps `object` alive as long as the registry. Features call this with the
    /// object their commands and views reach through `[weak self]`; without it
    /// that object is freed when `register(in:)` returns and its commands do nothing.
    public func keepAlive(_ object: AnyObject) {
        owned.append(object)
    }

    private var tearDownActions: [() -> Void] = []

    /// Runs `action` when the registry's shell goes away while the app runs on (the end of an
    /// incognito session). Features undo there what reaches beyond the registry.
    public func onTearDown(_ action: @escaping () -> Void) {
        tearDownActions.append(action)
    }

    /// Lets go of every feature. Their closures hold them, and some hold this registry.
    func tearDown() {
        let actions = tearDownActions
        tearDownActions = []
        for action in actions { action() }
        commands.removeAll()
        pageContent = nil
        owned.removeAll()
        guard let tabs = shell?.tabManager else { return }
        tabs.eventHooks.removeAll()
        tabs.pageGroup = nil
        tabs.popupPresenter = nil
        tabs.onTabClosed = nil
    }
}
