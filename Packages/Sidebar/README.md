# Sidebar

The vertical tab sidebar of the main window. Sidebar is a feature module: it
supplies the whole sidebar view to AppShell through `registry.sidebarContent`.

## What it does

From top to bottom:

- **Header**: the sidebar toggle, and Back, Forward and Reload (Stop while a page
  loads) beside the window buttons. Holding Back lists the tab's earlier pages.
  ⌘-clicking Back or Forward opens that page in a background tab.
- **URL bar**: shows the domain only. A click opens the command bar when it is
  installed; otherwise the field edits the full URL in place.
- **Favorites**: cards up to four per row, shared by every space. A click opens
  the favorite's own page without adding a sidebar row. Tabs and links dropped
  here become favorites. Right-click for Copy Link, Rename…, Mute, Edit Pinned
  Page, Back to Pinned URL, Duplicate, Remove Favorite and Close Tab.
- **Sections** other modules register above and below the tabs.
- **Space title**: the active space's icon and name.
- **Pinned**: tabs and nested folders. A collapsed folder still shows its open tabs.
- **Divider** with "Clear", which archives every Today tab.
- **Today**: a "+ New Tab" row, then unpinned tabs, newest first.
- **Bottom bar**: the Library button, bottom-bar sections from other modules
  (the space switcher), and a "+" menu (New Tab, New Folder, New Note when
  Notes is installed, New Space).

Pinned and Today are one `NSOutlineView` with:

- drag and drop between Pinned, Today, folders and Favorites, plus links dropped
  from outside; moving a tab into Pinned pins it, and out of Pinned unpins it;
- animated row inserts and removals (fades only with Reduce Motion);
- rename in place, a speaker button to mute audible tabs, and a "back to pinned
  URL" button on pinned tabs that wandered off;
- a context menu: Pin/Unpin, Add to Favorites, Rename, Duplicate, Copy URL,
  Mute/Unmute, Reset to Pinned URL, Move to Space, Close. Add to Favorites (like
  dropping a tab onto Favorites) moves the tab: its row leaves the sidebar and its
  page, as it is, becomes the favorite's. Folders get New Folder
  Inside, Rename and Delete Folder. Other features add entries through
  `registry.sidebarItemMenu`.

While the Library is open (`registry.library`), it takes the place of the
whole sidebar: a rail of sections with the selected one beside it.

## Main types

- `SidebarFeature` (`id = "sidebar"`). It registers:
  - the sidebar content (`registry.sidebarContent.setContent`), one
    `SidebarContainerView` per window;
  - command `sidebar.newFolder`, "New Folder", ⌥⇧⌘N, in the File menu;
  - command `sidebar.clearToday`, "Clear Today Tabs", command bar only.
- `SidebarContainerView`: the public view that holds everything above.

Internal pieces: `SidebarOutline` (the tab list, its drag and drop and menus),
`SidebarActions` (every change to tabs, folders and favorites, kept apart from
the views so it can be tested), `FavoritesGrid` and `FavoriteMenu`,
`SidebarHeader` and `BackButton`, `SidebarBottomBar`, `LibraryView`.

## Dependencies

Sidebar may import BrowserCore, EngineKit (public protocols only), AppShell
(registries and `TabManager`) and DesignSystem. It never imports another feature
module. It reaches other features only through commands (`tab.new`,
`commandbar.location.sidebar`, `library.show`, `space.new`, `note.new`) and
AppShell's registries.

## Tests

```sh
cd Packages/Sidebar && swift test
```

The tests cover rows and row animations, drop resolution and drag moves,
pinning, nested folders and their collapsed state, favorites and their menu,
rename, duplicate, Clear, mute, moving to another space, the URL bar, the Back
menu, hover, the Library taking the sidebar's place, and state surviving a
restart.

## More

- [Phase 5: Sidebar](../../docs/phases/05-sidebar.md)
- [Requests from Phase 5](../../docs/requests/05-sidebar.md)
- [Architecture](../../docs/ARCHITECTURE.md)
