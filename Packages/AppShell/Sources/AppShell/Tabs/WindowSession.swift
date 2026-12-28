import BrowserCore
import EngineKit
import Foundation
import Observation
import SwiftUI

/// What one browser window shows: its space, its selected item and the pages on screen in it.
/// Every window shares TabManager's tabs and BrowserStore's sidebar; only the selection is per window.
@MainActor
@Observable
public final class WindowSession: Identifiable {
    public let id = UUID()
    public internal(set) var activeSpaceID: SpaceID?
    /// The active space's sidebar.
    public internal(set) var contents = SpaceContents(items: [])
    public internal(set) var activeItemID: SidebarItemID?
    /// The tab on screen (nil: nothing selected, or its page is in another window).
    public internal(set) var activeTab: (any EngineTab)?
    /// Items whose pages are on screen in this window (the active one and its page group).
    public internal(set) var visibleItemIDs: Set<SidebarItemID> = []
    /// The selected item's page is on screen in another window.
    public internal(set) var isShownElsewhere = false
    /// Selected item in each space, for this window.
    @ObservationIgnored var activeItemBySpace: [SpaceID: SidebarItemID] = [:]
    @ObservationIgnored weak var manager: TabManager?

    init(manager: TabManager? = nil) { self.manager = manager }

    public var activeSpace: Space? { manager?.spaces.first { $0.id == activeSpaceID } }

    /// Latest state of the active tab. Views read this, not `activeTab?.state`:
    /// `tabStates` is observed, the engine tab's own state is not.
    public var activeTabState: TabState? { activeItemID.flatMap { manager?.tabStates[$0] } }
}

private struct WindowSessionKey: EnvironmentKey {
    static let defaultValue: WindowSession? = nil
}

public extension EnvironmentValues {
    /// The window a sidebar view sits in (nil outside a browser window).
    var windowSession: WindowSession? {
        get { self[WindowSessionKey.self] }
        set { self[WindowSessionKey.self] = newValue }
    }
}
