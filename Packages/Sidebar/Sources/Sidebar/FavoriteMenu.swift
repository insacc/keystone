import AppKit
import AppShell
import BrowserCore
import SwiftUI

/// Arc's own wording (read from its Favorites menu, Dec 2026), which says "Pinned" for favorites too.
enum FavoriteMenuText {
    static let copyLink = "Copy Link"
    static let rename = "Rename…"
    static let mute = "Mute"
    static let unmute = "Unmute"
    static let editPinnedPage = "Edit Pinned Page"
    static let replaceURL = "Replace Pinned URL with Current"
    static let editURL = "Edit…"
    static let resetURL = "Back to Pinned URL"
    static let showUnreadBadge = "Show Unread Badge"
    static let showNextMeeting = "Show Time to Next Meeting"
    static let duplicate = "Duplicate"
    static let remove = "Remove Favorite"
    static let closeTab = "Close Tab"
    static let renameTitle = "Rename Favorite"
    static let renameConfirm = "Rename"
    static let editURLTitle = "Edit Pinned URL"
    static let editURLConfirm = "Save"
    static let cancel = "Cancel"
}

/// A favorite's right-click menu, in Arc's order.
struct FavoriteMenu: View {
    let favorite: Favorite
    let loadedTab: SidebarItem?
    let isMuted: Bool
    let canReplaceURL: Bool
    let canResetURL: Bool
    /// Other features' entries for the favorite's loaded tab ("Open in Split View").
    let contributedItems: [SidebarItemMenuItem]
    let actions: SidebarActions
    let glance: FavoriteGlanceModel

    private var unreadBinding: Binding<Bool> {
        Binding { glance.isUnreadShown(for: favorite) } set: { shown in
            Task { await glance.setUnreadShown(shown, for: favorite) }
        }
    }

    private var meetingBinding: Binding<Bool> {
        Binding { glance.isMeetingShown(for: favorite) } set: { shown in
            Task { await glance.setMeetingShown(shown, for: favorite) }
        }
    }

    var body: some View {
        Button(FavoriteMenuText.copyLink) { actions.copyURL(of: favorite) }
        Divider()
        Button(FavoriteMenuText.rename, action: rename)
        Button(isMuted ? FavoriteMenuText.unmute : FavoriteMenuText.mute) {
            if let loadedTab { actions.toggleMute(loadedTab.id) }
        }
        .disabled(loadedTab == nil)
        Menu(FavoriteMenuText.editPinnedPage) {
            Button(FavoriteMenuText.replaceURL) { Task { await actions.replaceURLWithCurrentPage(favorite) } }
                .disabled(!canReplaceURL)
            Button(FavoriteMenuText.editURL, action: editURL)
        }
        if canResetURL {
            Button(FavoriteMenuText.resetURL) { Task { await actions.resetToFavoriteURL(favorite) } }
        }
        Toggle(FavoriteMenuText.showUnreadBadge, isOn: unreadBinding)
        if CalendarMeetings.isGoogleCalendar(favorite) {
            Toggle(FavoriteMenuText.showNextMeeting, isOn: meetingBinding)
        }
        Divider()
        ForEach(contributedItems.indices, id: \.self) { index in
            Button(contributedItems[index].title) { contributedItems[index].action() }
        }
        Button(FavoriteMenuText.duplicate) { Task { await actions.duplicateFavorite(favorite) } }
        Divider()
        Button(FavoriteMenuText.remove) { Task { await actions.removeFavorite(favorite) } }
        if let loadedTab {
            Divider()
            Button(FavoriteMenuText.closeTab) { Task { await actions.close(loadedTab) } }
        }
    }

    // The prompts run before any Task starts: a modal inside one would hold up the main actor.

    private func rename() {
        guard let title = Self.prompt(FavoriteMenuText.renameTitle, confirm: FavoriteMenuText.renameConfirm,
                                      current: favorite.title) else { return }
        Task { await actions.renameFavorite(favorite, to: title) }
    }

    private func editURL() {
        guard let address = Self.prompt(FavoriteMenuText.editURLTitle, confirm: FavoriteMenuText.editURLConfirm,
                                        current: favorite.url) else { return }
        Task { await actions.editURL(of: favorite, to: address) }
    }

    /// Tiles show no text to edit in place, so editing asks in an alert. Nil when cancelled.
    private static func prompt(_ title: String, confirm: String, current: String) -> String? {
        let input = NSTextField(string: current)
        input.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        input.usesSingleLineMode = true
        input.cell?.isScrollable = true
        let alert = NSAlert()
        alert.messageText = title
        alert.accessoryView = input
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: FavoriteMenuText.cancel)
        alert.window.initialFirstResponder = input
        return alert.runModal() == .alertFirstButtonReturn ? input.stringValue : nil
    }
}
