# Phase 5: Sidebar

The real sidebar replaces Phase 3's temporary list. It is supplied through AppShell's
`SidebarContentRegistry` (one `SidebarContainerView` per window).

## What was built

The sidebar, top to bottom:
1. **Navigation row**: back, forward and reload on the right of the traffic lights.
2. **URL bar** (`URLField`):
   - Shows the domain only, centred.
   - Clicking it runs `address.focus`: the command bar opens with the full URL and lists history and web matches.
   - Without the command bar, clicking, ⌘T and ⌘L edit the URL in the field itself (through `AddressBarModel`): the full URL is selected, Enter navigates (URL, domain or search, as in Phase 3) and Escape cancels.
   - The search icon at its left opens the command bar for the current tab, like ⌘L (`address.focus`).
3. **Favorites** (`FavoritesGrid`):
   - Square tiles, 4 per row, shared across spaces (BrowserCore `favorites`).
   - Clicking one opens its own page, outside the tab list: no row is added to Pinned or Today, and an open tab on the same site is left alone. Spaces that share a profile share the page.
   - The one on screen is highlighted, and a dot means its page is loaded.
   - ⌘W ends the page; the next click opens the saved URL. A page that closes itself (`window.close()`) also clears its tile's highlight and dot.
   - Drop a tab or a link to add it; dropping on a tile inserts before that tile.
   - Right-click (`FavoriteMenu`), in Arc's order and wording:
     - Copy Link: the saved URL.
     - Rename…: asks for a title. A blank one is ignored.
     - Mute / Unmute: disabled unless the favorite's tab is loaded.
     - Edit Pinned Page ▸ Replace Pinned URL with Current: saves the active tab's URL, whatever its site. On another site the favorite also takes that page's title and icon. Disabled when no web page is active or it is already the saved URL.
     - Edit Pinned Page ▸ Edit…: asks for a web address. Anything else is ignored.
     - Back to Pinned URL: only when the favorite's loaded tab is on another page.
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
   - Library button: runs `library.show` when a module registers it.
   - Bottom-bar sections from `SidebarSectionRegistry`. This is where the Phase 7 space switcher goes.
   - "+" menu: New Tab, New Folder, New Space (`space.new` if registered, otherwise creates a space directly).

Pinned and Today together are one `NSOutlineView` (`SidebarOutline`):
- **Drag and drop**:
  - Uses the gap feedback style, and moves animate (150 ms, spring curve).
  - Supported moves:
    - reorder within a section;
    - Today → Pinned pins the tab and records its `pinned_url`;
    - Pinned → Today unpins it and clears `pinned_url`;
    - into and out of nested folders;
    - onto Favorites.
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
- **Clicks**: a click activates a tab or toggles a folder. Double-clicking a pinned tab or a folder renames it in place.
- **Context menu**: Pin/Unpin, Add to Favorites, Rename, Duplicate, Copy URL, Mute/Unmute (disabled without a live engine tab), Reset to Pinned URL, Move to Space (submenu of the other spaces), Close. Split rows get Mute/Unmute for all their panes. Folders get New Folder Inside, Rename, Delete Folder.
- ⌘W on a pinned tab unloads it but keeps the item (TabManager behaviour from Phase 3).

Hiding: ⌘S (`sidebar.toggle`, in AppShell) collapses the sidebar and the page fills the window. Pointing at the window's left edge slides the same sidebar in over the page in an overlay panel, which closes when the pointer leaves. The AppShell side was committed on the Phase 3 branch ("sidebar content hook and sidebar hiding").

Commands: `sidebar.newFolder` (⌥⇧⌘N; ⌥⌘N went to Little Arc in Phase 11) and `sidebar.clearToday`.

## How to test

```sh
cd Packages/Sidebar && swift test   # 53 tests
scripts/check.sh
```

The tests cover:
- rows, and reusing entries when the structure has not changed;
- drop resolution for every zone, including invalid drops;
- animated local moves;
- pin and unpin by dragging;
- nested folders and cycle rejection;
- reordering;
- favorites (add, insert-before, open) and every action of their menu;
- rename, duplicate, Clear;
- reset to the pinned URL;
- mute, and move to another space;
- folder collapse state, and which rows a collapsed folder keeps (nested folders, splits, drops, clicks, arrow keys, accessibility);
- everything surviving a restart (on-disk database);
- the container filling the outline from TabManager.

Manual checks:
- Build nested folders.
- Drag tabs between Pinned, Today, folders and Favorites, and confirm the drag feels smooth.
- Right-click a favorite with its tab closed, open on the saved page, and open on another page, and check which entries are shown and enabled.
- Collapse a folder with one of its tabs open: that tab stays visible. Open another of its tabs from the command bar, then close both.
- Do the same with the arrow keys: select the folder's row, press Left, then Right.
- Rename with a double-click, then quit and relaunch: everything is kept.
- Play sound in a tab (a `<video>`, a detached `new Audio(url).play()`, or an `OscillatorNode` on `ctx.destination`): the row's speaker appears within about a second and hides after pausing or `ctx.suspend()`. Click it, right-click › Mute, or use ⌃⌘M: every indicator (row, favorite badge, media card, menu) shows the same state.
- ⌘S hides the sidebar; moving the pointer to the left edge reveals it, and it hides again when the pointer leaves.

The app was smoke-tested here: it launched with the new sidebar, loaded two sites and quit cleanly. Screen capture is blocked on this Mac, so I could not see or drag the sidebar.

## Left for later

- The Favorites menu was checked against Arc's in December 2026, on favorites whose tabs were closed. Arc's entries for a loaded favorite were not seen, so Back to Pinned URL, Unmute and Close Tab are unconfirmed: the first two use labels found in Arc's app, Close Tab's wording is ours, and so is the position of Back to Pinned URL and Close Tab. Arc also has these, which Keystone lacks:
  - Share (the system share submenu);
  - Change Icon…: favorites have no custom icon in BrowserCore;
  - Move to (another profile): Keystone's favorites are shared by every space;
  - Show Unread Badge and Show Time to Next Meeting, on some sites only;
  - Open in Split View for a favorite whose tab is closed, or for its own page: Split View's entry needs a tab stored in the sidebar.
- Favorites cannot be reordered by dragging yet; insert-before on drop works.
- Sound detection runs as a page script in each frame that the DevTools on-new-document script reaches. Cross-origin iframes that run out of process (YouTube or Spotify embeds) are not reached, so their audio is not shown. Mute still works on those tabs, because it silences the whole browser. Fixing it needs `Target.setAutoAttach` or a renderer-side injection in EngineKit.
- A Web Audio context that is running and connected to its destination counts as playing even when it outputs silence.
- Moving a tab to another space keeps its engine tab in the old profile until it is reloaded (Phase 7 wires spaces).
- Rows animate on drop. A reload caused by changes from elsewhere (another window, sync) does not animate. Neither do moves into or out of a folder showing only its open tabs, nor folder clicks that change several folders.

## Requests filed

None. The AppShell hooks this phase needed were added under Phase 3, which owns AppShell.
