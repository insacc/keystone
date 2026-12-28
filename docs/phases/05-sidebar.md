# Phase 5: Sidebar

The real sidebar replaces Phase 3's temporary list. It is supplied through AppShell's
`SidebarContentRegistry` (one `SidebarContainerView` per window).

## Drag completion

The sidebar now clears its drop target directly when a drag ends. Calling
`super.draggingEnded(_:)` raised an Objective-C exception on macOS because
`NSOutlineView` does not implement that optional callback. If the drag already
left the outline, the guard in `endDropTargeting()` prevents duplicate cleanup.

Run `swift test --package-path Packages/Sidebar --filter sidebarDragCompletionClearsTargetOnce`
and `scripts/check.sh`. For a manual check, reorder a tab, then drag it over a
page and press Escape. After each drag, select another tab and click a page
link. The app should stay open and respond to both clicks. Split View handles
dismissal of the page drop zones separately (#116). No new requests.

## What was built

The sidebar, top to bottom:
1. **Navigation row**: back, forward and reload on the right of the traffic lights.
   - One family of stemmed glyphs at one point size: `arrow.left`, `arrow.right` and `arrow.clockwise`, in secondary colour like the search glyph (the same colour at 35% opacity when disabled).
   - While the active tab loads, Reload becomes Stop (`xmark`, labelled "Stop") and calls `stop()`.
   - Reload is disabled on an idle tab with no URL (an empty new tab). Stop stays enabled during the first load of a new tab, before CEF reports the address. The click reads the load state when it happens, so it always does what the icon shows.
   - Checked against a slow-loading page: the tooltip (`AXHelp`) and VoiceOver label (`AXDescription`) both read "Stop" until the response ends, then "Reload".
   - The row is 32 pt tall, which centres the buttons on the traffic lights. The gap between buttons is 6 pt, shrinking to 2 pt in a narrow sidebar. The URL bar is 36 pt tall (`SidebarOutline.rowHeight`), with 14 pt between it and the buttons' hit boxes above and Favorites below. These values were not measured from Arc.
   - Holding Back (`BackButton`) for 0.35 s lists up to 10 of the tab's previous pages, nearest first. Drag to one and release, or click it, to go straight there.
   - ⌘-clicking Back or Forward opens the previous or next page in a background tab right below the current one (the top of Today when the current tab is pinned, a favorite or in a folder); the current tab stays on its page. Only the URL is loaded: no history, scroll position or form data is copied. Uses `TabManager.openHistoryPage(_:of:)` and `EngineTab.historyURL(_:)` (see `docs/requests/05-sidebar.md`). ⌘[ and ⌘] and the context menus are unchanged.
2. **URL bar** (`URLField`):
   - Shows the domain only, centred.
   - Clicking it runs `commandbar.location.sidebar` (falling back to `address.focus`): the command bar opens anchored to the field, with the full URL, and lists history and web matches.
   - Without the command bar, clicking, ⌘T and ⌘L edit the URL in the field itself (through `AddressBarModel`): the full URL is selected, Enter navigates (URL, domain or search, as in Phase 3) and Escape cancels.
   - The search icon at its left opens the command bar for the current tab, like ⌘L (`address.focus`).
3. **Favorites** (`FavoritesGrid`):
   - Cards of a fixed height, up to 4 per row (a short row stretches to the full width), shared across spaces (BrowserCore `favorites`).
   - Clicking one opens its own page, outside the tab list: no row is added to Pinned or Today, and an open tab on the same site is left alone. Spaces that share a profile share the page.
   - The one on screen is highlighted, and a dot means its page is loaded.
   - ⌘W ends the page; the next click opens the saved URL. A page that closes itself (`window.close()`) also clears its tile's highlight and dot.
   - Drop a tab or a link to add it; dropping on a tile inserts before that tile.
   - **Preview card** (`FavoritePreview.swift`): resting on a tile for half a second opens a card beside the sidebar.
     - It shows the icon, title, site, a picture of the page, the unread count and, for Google Calendar, the next meeting with **Join** (Meet, Zoom or Teams). A favorite with no loaded page reads "Click to open".
     - It closes 0.2 s after the pointer leaves both tile and card, and on a click elsewhere, a menu, a drag, the Library or a space switch. Moving to another tile switches it at once. The tile of the page on screen keeps its tooltip and has no card.
     - It is an overlay panel that never takes keyboard focus. Clicking it opens the favorite; Join opens the link in a new Today tab.
     - While the sidebar is revealed at the window's edge, the card sits beside the reveal panel. That panel closes when the pointer leaves it, and the card with it, so the card can be read there but not clicked.
   - **Unread badge** (`FavoriteUnread.swift`), top-left: the count in the loaded page's title, such as `(3) WhatsApp` or `Inbox (3) - me@x.com - Gmail`, up to "99+".
   - **Time to next meeting** (`CalendarMeetings.swift`), on Google Calendar favorites: `12m` within an hour of the start and `Now` until the end, in place of the dot.
     - Events are read from the loaded page's `data-eventid` chips by a script that only reads. It runs when the page finishes loading (again after 2 s and 5 s if no events were there yet), every 5 minutes, and when the card opens.
     - Only the English Calendar is understood. All-day and declined events are left out.
   - Badges and meetings come only from pages opened since launch (see Requests). Pictures and meetings stay in memory. `FavoriteGlanceModel` holds all of this and saves only what was turned off, under the `sidebar.favoriteGlance` setting. Each window has its own model, but all of them share one `SharedFavoriteGlanceSettings`, so a toggle shows in every window and none overwrites another's.
     - Each model reads the page its own window's space uses, focused or not. Meetings and pictures are kept per favorite and profile, so one account's never show for another's. Switching to a space with another profile reads that profile's loaded page again.
     - Only the focused window's sidebar opens cards, because overlays belong to that window.
   - Right-click (`FavoriteMenu`), in Arc's order and wording:
     - Copy Link: the saved URL.
     - Rename…: asks for a title. A blank one is ignored.
     - Mute / Unmute: disabled unless the favorite's tab is loaded.
     - Edit Pinned Page ▸ Replace Pinned URL with Current: saves the active tab's URL, whatever its site. On another site the favorite also takes that page's title and icon. Disabled when no web page is active or it is already the saved URL.
     - Edit Pinned Page ▸ Edit…: asks for a web address. Anything else is ignored.
     - Back to Pinned URL: only when the favorite's loaded tab is on another page.
     - Show Unread Badge, and on Google Calendar favorites Show Time to Next Meeting: on by default, saved per favorite. The second also controls the card's meeting row.
     - Open in Split View: Split View's own entry, only when the favorite's tab is a loaded sidebar tab and another tab is active. A favorite's own page cannot join a split yet.
     - Duplicate: opens the saved URL in a new Today tab.
     - Remove Favorite.
     - Close Tab: only when the favorite's tab is loaded. The favorite stays.
   - "The favorite's tab" is its own page when that is loaded. Otherwise it is the active tab if that is on the favorite's site, or else the first loaded one in the space.
4. **Pinned**: tabs and nested folders that collapse. A folder's collapsed state is stored in its payload as `{"collapsed": true}`.
   - A collapsed folder keeps its open tabs visible, indented under it. Clicking the folder again shows everything.
   - Left and Right arrow and VoiceOver's collapse and expand do the same as clicks. Such a folder counts as collapsed for them (`SidebarOutlineView.isItemExpanded`), though the outline item is natively expanded. Option-Right also expands the folders inside.
   - "Open" means the active item, or any tab opened since launch and not closed, including ones unloaded while idle. A split is open when any of its panes is.
   - With an open tab in a nested folder, the folders around it stay visible too. Clicking the inner one expands it and every collapsed folder around it.
   - A collapsed folder with nothing open shows only its own row.
   - The code is in `SidebarOutline+Folders.swift`; `SidebarEntry.shownChildren` decides which rows exist.
5. **Divider**: shows "Clear" on hover, which archives every Today tab.
6. **Today**: a "+ New Tab" row, then unpinned tabs, newest first.
7. **Bottom bar**:
   - Library button: runs `library.show` when a module registers it, which opens the Library (below).
   - Bottom-bar sections from `SidebarSectionRegistry`. This is where the Phase 7 space switcher goes.
   - "+" menu: New Tab, New Folder, New Note (when `note.new` is registered), New Space (`space.new` if registered, otherwise creates a space directly).

Pinned and Today together are one `NSOutlineView` (`SidebarOutline`):
- **Drag and drop**:
  - Uses the gap feedback style, and moves animate (150 ms, spring curve).
  - Supported moves:
    - reorder within a section;
    - Today → Pinned pins the tab and records its `pinned_url`;
    - Pinned → Today unpins it and clears `pinned_url`;
    - into and out of nested folders;
    - onto Favorites, which moves the tab: its row leaves the sidebar and its live page becomes the favorite's.
  - Links dropped from outside open as a tab at the drop point.
  - Not allowed: folders in Today, and a folder dropped into itself (this is checked in the UI and by BrowserCore).
  - `DropResolver` maps the outline's proposed drop to a BrowserCore section, parent and placement. It is unit-tested.
  - The local model moves first so the outline can animate; the store write follows.
- **Rows**:
  - Rows are 36 pt tall with a 4 pt gap (`SidebarOutline.rowHeight`, `rowSpacing`), so 40 pt apart. Arc's rows measured 41 pt apart in December 2026; how Arc splits that between row and gap is estimated, not measured.
  - Each row shows the favicon (live tab image, else a fetched and cached `favicon_url`) and the title.
  - The close button appears on hover.
  - A speaker icon on audible or muted tabs toggles mute. Its tooltip and accessibility label say what a click does ("Mute tab" / "Unmute tab"). Split View rows show it too, for their panes combined (`TabAudio`): playing if any unmuted pane is audible, else muted if any pane is muted; a click mutes every pane, or unmutes them all when muted.
  - Favorite tiles show a small speaker badge (top-right) while their own page plays sound or is muted. Clicking the badge toggles mute without opening the favorite.
  - Pinned tabs that have navigated away show a "back to pinned URL" button on hover.
  - Rows that appear or disappear animate (`SidebarOutline+Animation.swift`): a closed tab's row fades out over 0.2 s while the rows below slide up, and a new tab slides in. `SidebarRows.rowChanges(from:to:)` diffs the rows shown before and after each update. It falls back to a full reload when an entry moved to another parent, kept rows were reordered, a shown folder was expanded or collapsed, more than 12 rows changed, or the space switched. After the slide, the row now under the pointer shows its hover state and ✕ without the mouse moving. With Reduce Motion on, rows only fade. When tabs change inside a folder the outline shows natively collapsed, that folder is reloaded so its cached children are fresh. If the folder sits inside another natively collapsed folder and has no row, the nearest ancestor that has a row is reloaded instead (`SidebarRows.foldersToReload`).
- **Clicks**: a click activates a tab or toggles a folder. Double-clicking a pinned tab or a folder renames it in place.
- **Context menu**: Pin/Unpin, Add to Favorites, Rename, Duplicate, Copy URL, Mute/Unmute (disabled without a live engine tab), Reset to Pinned URL, Move to Space (submenu of the other spaces), Close. Add to Favorites moves the tab into Favorites (the row is deleted, not archived, and the page keeps its scroll, form input and history). Split rows get Mute/Unmute for all their panes. Folders get New Folder Inside, Rename, Delete Folder.
- ⌘W on a pinned tab unloads it but keeps the item (TabManager behaviour from Phase 3).

Hiding: ⌘S (`sidebar.toggle`, in AppShell) collapses the sidebar and the page fills the window. Pointing at the window's left edge slides the same sidebar in over the page in an overlay panel, which closes when the pointer leaves. The AppShell side was committed on the Phase 3 branch ("sidebar content hook and sidebar hiding").

**Library** (`LibraryView`), like Arc's: it takes the place of everything above while it is open.
- A rail of labelled icons picks the section; the section's list is beside it. The first open after launch shows Archived Tabs, later ones the last section used.
- Sections come from AppShell's `LibraryRegistry` (`registry.library`), since feature modules can't import each other:
  - Downloads (Essentials);
  - Notes (Extras): every space's notes, newest first, with search, New Note and Delete Note…;
  - Spaces (Spaces): switch, create, edit and delete;
  - Archived Tabs (Archive).
- Sections are built from `LibraryPane`, `LibraryRow` and the other parts in DesignSystem's `LibraryComponents.swift`.
- The sidebar widens to 420 pt and goes back to the remembered width on close. The Library's width is never saved. In the smallest window it narrows so the page keeps 300 pt.
- It closes with the button at the bottom of the rail, with Escape while focus is in it, when another tab, note or space is shown, and when the sidebar is hidden (⌘S, full-screen pages).
- With the sidebar hidden, opening the Library shows the sidebar and closing it hides the sidebar again.
- Swiping sideways over it does not switch spaces.
- Arc's Media, Easels and Boosts have no equivalent here; Notes stands in for Easels. History keeps its own window (⌘Y).

Commands: `sidebar.newFolder` (⌥⇧⌘N; ⌥⌘N went to Quick Window in Phase 11), `sidebar.newLiveFolder` and `sidebar.clearToday`.

### Live folders

A live folder is a Pinned folder that fills itself from an outside source, as in Arc. Create one with "New Live Folder…" in the "+" menu, the tab list's empty-area menu, the File menu or the command bar.

- **Sources**: an RSS or Atom feed (one tab per entry), or a public GitHub repository's open pull requests (one tab each, titled "#12 Title").
- **Limits**: the first 25 entries, feeds up to 5 MB, https only. `http://` addresses are upgraded, because the app has no App Transport Security exception. GitHub allows 60 requests an hour without signing in.
- **Refreshing**: 10 seconds after launch and every minute, folders whose last attempt is at least 30 minutes old refresh. "Refresh" in the folder's menu does it now. A failed refresh keeps the tabs, turns the icon into an orange triangle and shows the reason in the tooltip and menu.
- **Matching**: an entry's link is its tab's `pinnedURL`. A refresh adds, removes, retitles and reorders tabs. It never touches names the user gave, splits made from entries, or tabs that are open; an open tab whose entry is gone goes at the first refresh after it is closed.
- **Other tabs in the folder**: closing a split's pane, or separating a split, can leave a tab in the folder that the source never listed. The folder records the tabs it added (`LiveFolderPayload.added`, item id to entry link), and a refresh only deletes, retitles or reorders those.
- **Dismissing**: "Remove from Folder", or dragging a tab out, keeps that entry from coming back while the source still lists it. Nothing can be dropped into a live folder.
- **Storage**: the source and refresh state are in the folder's payload (`FolderPayload.live`), next to `collapsed`. Always change that payload inside one `updateItem` transaction, and decode it with `FolderPayload.decode`: a plain `JSONDecoder` fails on its dates.
- **Code**: `LiveFolderSource.swift` (types, input parsing, strings), `LiveFolderFetcher.swift` (download and parsing), `LiveFolderController.swift` (schedule and store changes), `LiveFolderSheet.swift`.

## How to test

```sh
cd Packages/Sidebar && swift test
scripts/check.sh
```

The tests cover:
- rows, and reusing entries when the structure has not changed;
- drop resolution for every zone, including invalid drops;
- animated local moves;
- which row changes animate and which reload (closing and opening tabs, in folders, moves, reorders, collapsing, too many changes);
- pin and unpin by dragging;
- nested folders and cycle rejection;
- reordering;
- favorites (add, insert-before, open) and every action of their menu;
- the preview card (delays, position, size, switching, what closes it, clicks), unread counts, Calendar labels, captions and join links, the two menu toggles across windows and a relaunch, and spaces and windows with different profiles;
- rename, duplicate, Clear;
- reset to the pinned URL;
- mute, and move to another space;
- folder collapse state, and which rows a collapsed folder keeps (nested folders, splits, drops, clicks, arrow keys, accessibility);
- everything surviving a restart (on-disk database);
- the container filling the outline from TabManager;
- live folders: reading addresses, RSS, Atom and GitHub answers and every error; creating, refreshing, scheduling, removing, dragging out, refused drops, menus and the sheet (with a fake loader, so without network);
- the Library taking the sidebar's place, and closing on Escape or when another tab or space is shown.

The Library's registry, widths and hidden-sidebar behaviour are tested in AppShell (`LibraryTests.swift`).

Manual checks:
- Build nested folders.
- Drag tabs between Pinned, Today, folders and Favorites, and confirm the drag feels smooth.
- Right-click a favorite with its tab closed, open on the saved page, and open on another page, and check which entries are shown and enabled.
- Favorite previews (Gmail and Google Calendar as favorites, each opened once, then another tab shown):
  - Rest on a tile: after half a second a card with a picture of the page opens beside the sidebar, level with the tile. Move onto the card (it stays), onto another tile (it switches at once), then away (it closes).
  - Rest on a favorite not opened since launch ("Click to open", no picture) and on the highlighted one (title tooltip, no card).
  - Type in the page while a card is open: the text goes to the page.
  - Right-click a tile with its card open: the card closes and the menu opens. Open the Library and switch spaces with a card open: it closes.
  - Hide the sidebar with ⌘S, point at the window's left edge and rest on a tile: the card opens beside the revealed sidebar and closes with it.
  - Gmail's tile shows the inbox's unread count and follows it. Uncheck Show Unread Badge, relaunch, open Gmail: still no badge.
  - With a meeting in the next hour, Calendar's tile counts down and then reads "Now". Its card shows the title, time and, with a video link, Join, which opens the link at the top of Today. Nothing on the Calendar page changes.
  - With Calendar opened in two spaces that use different profiles, switch between them: the tile and card show that profile's meetings at once. A second window on the other space keeps its own badge and caption, whichever window is focused.
- Collapse a folder with one of its tabs open: that tab stays visible. Open another of its tabs from the command bar, then close both.
- Do the same with the arrow keys: select the folder's row, press Left, then Right.
- Rename with a double-click, then quit and relaunch: everything is kept.
- Play sound in a tab (a `<video>`, a detached `new Audio(url).play()`, or an `OscillatorNode` on `ctx.destination`): the row's speaker appears within about a second and hides after pausing or `ctx.suspend()`. Click it, right-click › Mute, or use ⌃⌘M: every indicator (row, favorite badge, media card, menu) shows the same state.
- Visit four pages in one tab and hold Back: the three earlier pages are listed. Keep holding, drag to the last one and release; Forward then leads through the others. Repeat with Escape (nothing changes), with a quick click (one page back), in the sidebar revealed at the window's edge, and in a pinned tab with a page on another site (it loads in the tab, not in a Peek).
- Visit pages A, B and C in one Today tab and ⌘-click Back: B opens in a background tab directly below, and the tab stays selected on C with Back and Forward enabled as before. Go back to B and ⌘-click Forward: C opens the same way. A plain click and ⌘[ / ⌘] still navigate in place, and ⌘-clicking a disabled button does nothing.
- Live folders (launch with `KEYSTONE_DATA_DIR` set to a scratch directory):
  - "+" › New Live Folder…, enter `https://github.com/swiftlang/swift/releases.atom`: a folder with the releases appears at the bottom of Pinned. A feed served by `python3 -m http.server` does not work, because it is plain http.
  - Choose GitHub Pull Requests and enter `swiftlang/swift`: 25 tabs titled "#number title" appear.
  - Turn Wi-Fi off and choose Refresh in the folder's menu: its tabs stay, the icon becomes an orange triangle, and the tooltip says why. Turn it on and refresh: both return to normal.
  - Drag a tab onto the folder: no drop indicator. Drag one of its tabs out to Pinned and refresh: it is not added again.
  - Collapse the folder, quit and relaunch: it is still collapsed and still refreshes.
- ⌘S hides the sidebar; moving the pointer to the left edge reveals it, and it hides again when the pointer leaves.
- Row animations (launch with `KEYSTONE_DATA_DIR` set to a scratch directory, open 6 Today tabs):
  - Close a middle tab with its ✕: the row fades out over about 0.2 s and the rows below slide up, with no jump. The row now under the pointer shows its hover state and ✕ without moving the mouse.
  - Click ✕ on three tabs quickly: each removal animates, and no rows end up blank, duplicated or out of order.
  - ⌘T, then Enter on a URL: the new tab slides in instead of the list reloading.
  - Still a plain reload, as before: switching spaces (Ctrl+1/2; the space is read from the contents' items, since `activeSpaceID` changes before the new contents arrive), emptying a space or opening the first tab in an empty one, Clear on more than 12 Today tabs, collapsing or expanding folders, drag-and-drop reordering.
  - With Reduce Motion on (System Settings › Accessibility › Display), closing a tab only fades its row.
- Open the Library from the bottom bar, go through each section, drag the window by its top row, and swipe sideways over it: the space must not change.

To capture the Library without taking focus (a window does appear on screen), after `make build`:

```sh
KEYSTONE_UI_TOUR_STEPS=library,archive,library-downloads,library-notes,library-spaces scripts/ui-tour.sh
```

The app was smoke-tested here: it launched with the new sidebar, loaded two sites and quit cleanly. Screen capture is blocked on this Mac, so I could not see or drag the sidebar.

## Left for later

- The Favorites menu was checked against Arc's in December 2026, on favorites whose tabs were closed. Arc's entries for a loaded favorite were not seen, so Back to Pinned URL, Unmute and Close Tab are unconfirmed: the first two use labels found in Arc's app, Close Tab's wording is ours, and so is the position of Back to Pinned URL and Close Tab. Arc also has these, which Keystone lacks:
  - Share (the system share submenu);
  - Change Icon…: favorites have no custom icon in BrowserCore;
  - Move to (another profile): Keystone's favorites are shared by every space;
  - Open in Split View for a favorite whose tab is closed, or for its own page: Split View's entry needs a tab stored in the sidebar.
- Live folders: private repositories and GitHub sign-in, other sources (GitHub issues, Linear), finding a feed from a web page's address, and unread badges. Unpinning an entry's tab, adding it to Favorites or moving it to another space does not dismiss the entry, so the next refresh adds it again.
- Favorites cannot be reordered by dragging yet; insert-before on drop works.
- Sound detection runs as a page script in each frame that the DevTools on-new-document script reaches. Cross-origin iframes that run out of process (YouTube or Spotify embeds) are not reached, so their audio is not shown. Mute still works on those tabs, because it silences the whole browser. Fixing it needs `Target.setAutoAttach` or a renderer-side injection in EngineKit.
- A Web Audio context that is running and connected to its destination counts as playing even when it outputs silence.
- Moving a tab to another space keeps its engine tab in the old profile until it is reloaded (Phase 7 wires spaces).
- Rows animate on drop, and rows added or removed by any update animate. Moves and reorders that come from elsewhere (another window, sync) reload without animation. So do moves into or out of a folder showing only its open tabs, folder clicks that change several folders, and closing the last open tab of a folder collapsed to its open tabs.

## Requests filed

`docs/requests/05-sidebar.md`: `LibraryRegistry`, done with the Library; loading a favorite's page in the background (`TabManager.preloadFavorite(_:)`), open. The other AppShell hooks this phase needed were added under Phase 3, which owns AppShell.
