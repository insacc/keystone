import BrowserCore
import EngineKit
import Foundation

/// Pages outside the sidebar: Quick Windows and Peek cards.
extension TabManager {
    /// The sidebar item a live tab shows; nil for detached tabs and popups.
    public func sidebarItemID(for tab: any EngineTab) -> SidebarItemID? { itemID(for: tab) }

    /// An engine tab in a space's profile that no sidebar item owns. Its popups,
    /// context menu, downloads and permissions go through the usual hooks.
    /// The caller hosts its view and closes it (or adopts it).
    public func makeDetachedTab(url: URL?, in space: SpaceID? = nil) -> (any EngineTab)? {
        guard !hasEnded, let space = space ?? activeSpaceID else { return nil }
        let tab = engineProfile(for: space).makeTab(url: url, options: TabOptions(startsHidden: false))
        tab.delegate = tabDelegate
        return tab
    }

    /// Moves a detached tab into a space as its top Today tab and shows it,
    /// keeping the page as it is (scroll, form input, history) when the space
    /// uses the same profile; otherwise the page reloads in that profile.
    @discardableResult
    public func adopt(_ tab: any EngineTab, into space: SpaceID) async -> SidebarItemID? {
        let session = currentSession
        let url = tab.state.url
        guard let item = try? await store.createTab(in: space, url: url?.absoluteString ?? "about:blank",
                                                    placement: .top) else { return nil }
        itemsByID[item.id] = item
        guard !hasEnded else {  // the incognito session ended while the store was writing
            tab.close()
            return nil
        }
        // The page may have finished loading already, so no later change would save these.
        savePageDetails(tab.state, for: item.id)
        if tab.profile === engineProfile(for: space) {
            track(tab, as: item)
            tab.setHidden(true)
        } else {
            tab.close()
        }
        await activate(item.id, in: session)  // switches the window to `space` when needed
        return item.id
    }
}
