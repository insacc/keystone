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
   - Right-click → Remove.
4. **Pinned**: tabs and nested folders that collapse. A folder's collapsed state is stored in its payload as `{"collapsed": true}`.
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
  - Each row shows the favicon (live tab image, else a fetched and cached `favicon_url`) and the title.
  - The close button appears on hover.
  - A speaker icon on audible or muted tabs toggles mute.
  - Pinned tabs that have navigated away show a "back to pinned URL" button on hover.
- **Clicks**: a click activates a tab or toggles a folder. Double-clicking a pinned tab or a folder renames it in place.
- **Context menu**: Pin/Unpin, Add to Favorites, Rename, Duplicate, Copy URL, Reset to Pinned URL, Move to Space (submenu of the other spaces), Close. Folders get New Folder Inside, Rename, Delete Folder.
- ⌘W on a pinned tab unloads it but keeps the item (TabManager behaviour from Phase 3).

Hiding: ⌘S (`sidebar.toggle`, in AppShell) collapses the sidebar and the page fills the window. Pointing at the window's left edge slides the same sidebar in over the page in an overlay panel, which closes when the pointer leaves. The AppShell side was committed on the Phase 3 branch ("sidebar content hook and sidebar hiding").

Commands: `sidebar.newFolder` (⌥⇧⌘N; ⌥⌘N went to Little Arc in Phase 11) and `sidebar.clearToday`.

## How to test

```sh
cd Packages/Sidebar && swift test   # 17 tests
scripts/check.sh
```

The tests cover:
- rows, and reusing entries when the structure has not changed;
- drop resolution for every zone, including invalid drops;
- animated local moves;
- pin and unpin by dragging;
- nested folders and cycle rejection;
- reordering;
- favorites (add, insert-before, open);
- rename, duplicate, Clear;
- reset to the pinned URL;
- mute, and move to another space;
- folder collapse state;
- everything surviving a restart (on-disk database);
- the container filling the outline from TabManager.

Manual checks:
- Build nested folders.
- Drag tabs between Pinned, Today, folders and Favorites, and confirm the drag feels smooth.
- Rename with a double-click, then quit and relaunch: everything is kept.
- ⌘S hides the sidebar; moving the pointer to the left edge reveals it, and it hides again when the pointer leaves.

The app was smoke-tested here: it launched with the new sidebar, loaded two sites and quit cleanly. Screen capture is blocked on this Mac, so I could not see or drag the sidebar.

## Left for later

- Favorites cannot be reordered by dragging yet; insert-before on drop works.
- Moving a tab to another space keeps its engine tab in the old profile until it is reloaded (Phase 7 wires spaces).
- Rows animate on drop. A reload caused by changes from elsewhere (another window, sync) does not animate.

## Requests filed

None. The AppShell hooks this phase needed were added under Phase 3, which owns AppShell.
