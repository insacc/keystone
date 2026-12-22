# Phase 3: App shell and TabManager

## What was built

**Window** (`MainWindowController`, `RootSplitViewController`, `PageContainerView`)
- The title bar is hidden over a full-size content view. The traffic lights sit on the sidebar.
- The sidebar is resizable from 200 to 400 pt. Dragging the divider saves the width.
- A divider drag stops at the minimum width; only ⌘S (`setSidebarHidden`) collapses the sidebar.
- The active tab's view floats in the content area: 8 pt inset, 10 pt rounded corners, soft shadow.
- A crashed tab shows a native "This page crashed" notice with a Reload button.
- The window frame and sidebar width are saved through `BrowserStore.windowState` and restored on launch.
  - A saved frame that no longer fits any screen is ignored.
- Closing the window quits. `Shell.quit()` saves first. SIGTERM takes the same path.

**TabManager** (`@MainActor @Observable`)
- Maps BrowserCore sidebar items to engine tabs.
  - Engine tabs are created when an item is activated, or when a page opens
    a background tab.
  - Switching tabs shows and hides views. Nothing reloads.
- Inactive, silent tabs are unloaded after `idleUnloadMinutes` (default 30). They restore on activation.
  - The setting key is `appshell.idleUnloadMinutes`. It is also in Settings → General.
- Every 10 minutes it archives stale Today tabs using BrowserCore's per-space rules. The active tab and audible tabs are kept.
- Keeps BrowserCore up to date:
  - URL, title and favicon go through the batched `updateTab`.
  - `last_active_at` is updated on activation.
  - Completed http(s) loads are recorded in history, and the history title is updated when the page title changes.
- Engine events:
  - Background tabs open right below the opener; foreground ones are activated.
  - `window.open` popups (OAuth, payments) go to `popupPresenter`. The Shell shows them in a small native window that closes when the page calls `window.close()`.
  - There is a temporary context menu (link, edit, back, reload, inspect) until Phase 9.
  - There is a temporary permission prompt (an NSAlert sheet).
- Closing a tab:
  - A Today tab goes to the archive (reason `closed`).
  - A pinned tab keeps its item and only loses its engine tab.
  - Selection moves to the tab below, or else the one above.
- Restart: the active space and the active tab in each space are restored. Only the selected tab loads.

**Address input** (`AddressInput.url(for:searchTemplate:)`)
- URLs with a scheme are used as-is.
- Domain-like input gets `https://`; localhost and IPv4 addresses get `http://`.
- Anything else becomes a search using the configured template (default Google; the setting key is `appshell.searchTemplate`).

**Registries**
- `FeatureRegistry` holds them all. Usage is in docs/ARCHITECTURE.md.
- `CommandRegistry`: id, title, keywords, shortcut, menu, isEnabled, action, plus ranked `search(_:)` for the command bar.
- `ShortcutRegistry` builds the whole main menu:
  - standard app, edit and window items plus every command that has a `menu`;
  - groups with separators;
  - `trailingGroup` places a command after the standard trailing items;
  - `conflicts` reports duplicate shortcuts.
- `SettingsPaneRegistry`: a Settings window with one toolbar tab per pane (SwiftUI content). General is built in.
- `SidebarSectionRegistry`: top, bottom and bottom-bar contributions.
- `SidebarContentRegistry`: the Sidebar feature supplies the whole sidebar view. Without it, the window uses the built-in list.
- Sidebar hiding (added with Phase 5):
  - `MainWindowController.setSidebarHidden(_:)` collapses the split (150 ms) and hides the traffic lights.
  - While hidden, an 8 pt strip at the left edge reveals the same sidebar view in an overlay panel. A check every 0.1 s closes the panel once the pointer is outside it, allowing up to 60 pt of overshoot past its left side. The `sidebar.toggle` command is bound to ⌘S.
  - The reveal also fires when the pointer leaves the page through its left side (up to 50 pt past it), so fast sweeps that skip the strip still open the panel.
  - `OverlayHost.showView` takes AppKit views.
- `OverlayHost`: SwiftUI in borderless child `NSPanel`s.
  - Anchors: window rect, window-centred, page rect, page-centred, page top-trailing.
  - Optional focus.
  - Dismissed by Escape or an outside click.
  - Follows the window when it moves or resizes.

**Temporary UI** (until Phase 5 and Phase 6)
- A SwiftUI sidebar with back, forward and reload buttons, an address field, and a plain list of pinned and Today tabs (favicon, title, audio icon, close).
- Built-in commands:

| Shortcut | Command |
|---|---|
| ⌘T | new tab (focuses the address field) |
| ⌘W | close tab |
| ⌘L | focus the address field |
| ⌘R | reload |
| ⇧⌘R | reload without cache |
| ⌘[ | back |
| ⌘] | forward |
| ⌥⌘I | DevTools |
| ⌘, | Settings |
| ⌘Q | quit, saving first |

**App**
- `AppDelegate` opens `Keystone.sqlite`, creates the `Shell`, installs features and builds the menu.
- `http`, `https` and `file` URLs given on the command line open as tabs. `application(_:open:)` does the same for links from other apps.
- `KEYSTONE_DATA_DIR` points a run at a scratch data folder.
- `App/Sources/MainMenu.swift` is removed: the menu now comes from the registry.

## How to test

```sh
cd Packages/AppShell && swift test      # registries, address parsing, TabManager on FakeEngine, window layout
scripts/check.sh

# Real engine, scratch profile:
make build
KEYSTONE_DATA_DIR=/tmp/ks Keystone.app/Contents/MacOS/Keystone https://example.com https://news.ycombinator.com
sqlite3 /tmp/ks/Keystone.sqlite "select section, current_url, title from sidebar_items; select title from history;"
kill -TERM <pid>   # quits through the save path; relaunch without URLs to see the restore
```

Verified here with the real engine:
- Three sites (example.com, Wikipedia, Hacker News) loaded.
- Their titles and favicons reached `sidebar_items`, and three history rows were written.
- SIGTERM quit cleanly and saved the window frame.
- Relaunching restored the three tabs and re-activated the selected one (its `last_active_at` moved). The others stayed unloaded.

Manual (needs a person at the keyboard):
- Browse several sites and switch tabs (no reload).
- Sign into Google: the account popup opens as a small window and closes itself.
- Drag the sidebar divider, quit and relaunch: the width is kept.
- Visit `chrome://crash` in a tab: the crash notice appears, and Reload recovers.

## Left for later

- Multiple windows. `Shell` holds one `MainWindowController`, and closing it quits.
- Popups belong to no sidebar item, so closing their opener leaves them open.
- Permission prompts, context menu and the address field are stand-ins. Phases 9 and 6 replace them, and Phase 5 replaces the sidebar.
- Sleeping tabs show a fresh load when restored. A snapshot placeholder would be nicer.

## Requests filed

None.
