# Phase 9: Browser essentials and shortcuts

## What was built (Packages/Essentials)

The feature plugs into AppShell via `TabManager.eventHooks` (added on the Phase 3 branch for this, commit de4b3ae), commands, sidebar sections and settings panes.

- **Find in page** (⌘F, ⌘G / ⇧⌘G)
  - A small native bar at the page's top-right (an OverlayHost panel).
  - Shows the match count ("2 of 7", "No matches") and has a match-case toggle.
  - Enter goes to the next match, Shift+Enter to the previous one, Esc closes.
- **Zoom** (⌘= / ⌘- / ⌘0)
  - Uses Chrome's zoom steps (25%–500%).
  - Remembered per site (host without www.) in the setting `essentials.zoomBySite`.
  - Applied when any tab moves to that site; other open tabs on the site follow the change.
  - A brief "125%" indicator appears.
- **Downloads**
  - Saved to ~/Downloads, or a folder set in Settings › Downloads. Names are made unique: "file (1).pdf".
  - When a download completes it gets the `com.apple.quarantine` attribute (agent Keystone, type WebDownload, data and origin URLs), as Safari does.
  - A downloads button in the sidebar's bottom bar shows a progress ring while downloads run.
  - Its popover (also ⌥⌘L) lists downloads with open (double-click), Show in Finder, cancel, retry, copy link and Clear.
  - The Library's Downloads section (`DownloadsLibraryView`) lists the same downloads, with Clear Finished and Open Downloads Folder in its ellipsis menu. Records aren't kept between launches.
  - A finished download can be dragged from any downloads list (sidebar popover, ⌥⌘L popover, Library) onto a page to upload it, or into another app; the drag copies the file.
- **Page context menus**
  - Native NSMenus built from EngineKit's params.
  - Links: open in new tab, open in another space, copy link.
  - Images: open in a new tab, save as…, copy, copy address.
  - Selection: copy, search for "…".
  - Editable fields: spelling suggestions, cut/copy/paste/paste and match style/select all.
  - Plain page: back, forward, reload, copy page URL, print.
  - Every menu ends with Inspect Element.
  - Open Link/Image in New Tab opens a background tab right below the right-clicked tab when it is a top-level Today tab of the active space; otherwise (pinned, favorite, folder, split, untracked) at the top of Today.
- **Permission prompts** (camera, microphone, screen sharing, location, notifications, clipboard…)
  - A native panel at the page's top-left, next to the sidebar's address field, with Allow / Block and "Remember for this site".
  - Decisions are remembered per site *and profile* (setting `essentials.sitePermissions`) and fed back to the engine's `PermissionStore`.
  - Dismissing the prompt denies without remembering.
  - Settings › Site Permissions lists the decisions and lets you forget them.
- **HTML5 full screen**: when a page goes full screen, the window enters full screen and the sidebar hides. Both are restored on exit.
- **Print** (⌘P) and **Export as PDF…**. Export currently goes through the print panel's PDF menu; see requests.
- **Copy URL** (⇧⌘C) shows a "Copied" toast. Essentials now owns this command; CommandBar's copy was removed.
- **Open files**
  - File › Open File… (⌘O) opens .html, PDF, images and text as tabs.
  - file:// URLs and files passed at launch or dropped on the Dock icon were already handled by AppDelegate.
- **Settings panes**
  - General (search engine, startup: reopen the last tab or start with a new tab, idle unload) lives in AppShell. The startup choice was added there on the Phase 3 branch.
  - Downloads (folder).
  - Site Permissions.
  - Shortcuts: read from the command and shortcut registries, and flags conflicts.
- **Arc's shortcuts**, all in the menu bar:
  - Built in to AppShell or CommandBar: ⌘T, ⌘L, ⌘W, ⇧⌘T, ⌘S.
  - Added here:
    - ⇧⌘C.
    - ⌘1…⌘8: the nth favorite, then pinned tabs. A favorite opens its own page, outside the tab list, like clicking it.
    - ⌘9: the last tab.
    - ⌃Tab / ⌃⇧Tab: recently used order. Quick repeated presses walk further back; after a pause it toggles between the last two.
    - ⌘D: pin / unpin.
    - ⌃⌘M: mute / unmute the active tab (Tabs › Mute / Unmute Tab; "mute" in the command bar). Not an Arc shortcut. Audio of out-of-process cross-origin iframes is not detected (see 05-sidebar), but mute covers it.
  - DevTools stays on ⌥⌘I (AppShell).

## How to test

```sh
cd Packages/Essentials && swift test
scripts/check.sh
```

The tests cover:
- Command and shortcut registration, with no conflicts and with the commands present in the main menu.
- Find counts, case matching and close.
- Zoom steps and per-site memory.
- Context menu contents for links, images, selections, editable fields and the plain page, including Inspect Element and background open.
- Image save with quarantine.
- Downloads: unique names, progress, quarantine on completion, cancel and retry.
- Permissions remembered across a relaunch and per profile, dismissal and forgetting.
- ⌃Tab recently-used walk.
- ⌘1…9 targets and ⌘D pin/unpin.

Manual checks (need the real window):
1. ⌘F on a long page: type, then Enter / Shift+Enter; the count updates; Esc closes.
2. ⌘= twice on a site, then open another tab on the same site: it is at 125%. ⌘0 resets.
3. Download a file: the sidebar's bottom bar shows the ring. Then run `xattr -p com.apple.quarantine ~/Downloads/<file>`.
4. Right-click a link, an image, selected text and an input field: check each menu.
5. Open a camera test page and allow with "Remember". Relaunch: there is no prompt.
6. Make a YouTube video full screen: the window fills the screen, with no sidebar. Esc restores it.
7. ⌘P prints. ⇧⌘C shows "Copied". ⌘1, ⌘9, ⌃Tab and ⌘D work. ⌃⌘M mutes and unmutes a tab playing sound.
8. ⌘O opens a local .html file.

## Left for later / requests

Filed in `docs/requests/09-essentials.md`:
- `EngineTab.printToPDF` for a direct PDF export.
- `EngineTab.download(_:)` for retry and cookie-aware image saves.
- Inspect element at the clicked point.
- `CFBundleDocumentTypes` / `CFBundleURLTypes` in App/Info.plist.

The downloads button stays in the bottom bar next to the Library button. The bottom bar is hidden while the Library is open; its Downloads section shows progress instead.
