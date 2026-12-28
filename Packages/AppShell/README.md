# AppShell

The browser window, `TabManager` and the registries that feature modules plug into.
AppShell is a core module in the App UI layer: it sits between the feature modules
above it and BrowserCore and EngineKit below it.

## What it does

- Runs the browser through `Shell`: the store, the engine, `TabManager`, the browser
  windows, the Settings window and popups.
- Supports several browser windows. They share the same spaces and tabs; each has its own
  `WindowSession` (selected space and tab). A page is on screen in one window at a time;
  the others offer **Show Here**. Commands and overlays act on the focused window.
- Draws a browser window: a hidden title bar over full-size content, a resizable
  sidebar (200 to 400 pt, remembered) and the page floating on a themed surface.
  A crashed tab shows a native notice with a Reload button.
- Hides the sidebar with ⌘S. While it is hidden, pointing at the window's left
  edge slides the same sidebar in over the page.
- Connects BrowserCore's sidebar items to live engine tabs (`TabManager`), and
  writes URL, title, favicon and history back to BrowserCore.
- Unloads idle, silent tabs and archives stale Today tabs in the background.
- Builds the whole menu bar from registered commands, so every shortcut is also
  a menu item.
- Shows floating UI (command bar, Peek, find bar, popovers) in child panels of
  the window, never as subviews over the page (`OverlayHost`).
- Decides where links from other apps open (`ExternalLinkRouter`). Links that
  arrive before the window is up wait for it.
- Ships a plain fallback sidebar for when no Sidebar feature is installed.

Built-in commands:

| Id | Shortcut | Title |
|---|---|---|
| `app.settings` | ⌘, | Settings… |
| `app.quit` | ⌘Q | Quit Keystone (saves first) |
| `tab.new` | ⌘T | New Tab |
| `window.new` | ⌘N | New Window |
| `tab.close` | ⌘W | Close Tab |
| `address.focus` | ⌘L | Open Location… |
| `page.reload` | ⌘R | Reload Page |
| `page.reloadIgnoringCache` | ⇧⌘R | Reload Without Cache |
| `page.back` | ⌘[ | Back |
| `page.forward` | ⌘] | Forward |
| `sidebar.toggle` | ⌘S | Toggle Sidebar |
| `page.devtools` | ⌥⌘I | Developer Tools |

It also registers its own Settings sections: the default-browser callout and the
Profile Settings hint (General), the search engine (Profiles), startup and idle
unload (Advanced).

## Main types

- `Shell`: the running browser. The app creates one, installs features into
  `shell.registry`, then calls `showWindow()`.
- `KeystoneFeature`: the protocol every feature module implements (`id` and
  `register(in:)`).
- `FeatureRegistry`: the installed features and every registry they use:
  - `commands` (`CommandRegistry`): `Command`s by id, with ranked `search(_:)`
    for the command bar. The user's custom shortcuts (`setShortcut`,
    `setShortcutOverrides`) live here and are applied on every `register`.
  - `shortcuts` (`ShortcutRegistry`): builds the main menu from commands that
    have a `menu`, and reports `conflicts`.
  - `settingsPanes` (`SettingsPaneRegistry`): `SettingsSection`s, each a card on
    one of the five Settings tabs (`SettingsTab`).
  - `sidebarSections` (`SidebarSectionRegistry`): views at `.top`, `.bottom` or
    in the `.bottomBar` of the sidebar.
  - `sidebarContent` (`SidebarContentRegistry`): the whole sidebar view, made
    once per window for its `WindowSession`.
  - `urlBarAccessories` (`URLBarAccessoryRegistry`): small controls inside the URL bar.
  - `commandBarProviders` (`CommandBarProviderRegistry`): extra command bar results.
  - `library` (`LibraryRegistry`): the Library's sections and whether it is open.
  - `sidebarItemMenu` (`SidebarItemMenuRegistry`): extra context-menu entries
    for sidebar rows.
  - `externalLinks` (`ExternalLinkRouter`): ordered rules for links from other
    apps, plus `presentQuickWindow`.
  - `pageContent`: replaces the page area for an item (Split View).
  - `spaceThemeEditor`: the theme picker in the space sheet.
  - `overlays` (`OverlayHost`): child panels anchored to the window or the page.
  - `keepAlive(_:)`: keeps a feature's objects alive for the registry's lifetime.
- `TabManager` (`@Observable`): spaces, live tabs and their `tabStates`, and the windows'
  `sessions`. Its active space and item are those of `currentSession`, the focused window's. Opens, activates, closes, archives and moves items; makes
  and adopts detached tabs; opens favorites' pages; saves window geometry.
- `WindowSession` (`@Observable`): one window's space, contents, selected item and pages on
  screen. Code that draws a window reads this, not `TabManager`'s active properties. SwiftUI
  sidebar sections get it from `@Environment(\.windowSession)`.
- `TabEventHooks` (`tabManager.eventHooks`): lets features take over page events
  such as the context menu, permissions, downloads, full screen, new tabs, Peek
  and navigation decisions.
- `AddressInput`: turns typed text into a URL or a search.
- `SpaceTransition`: notifications that follow a space swipe.
- `MainWindowController`, `WindowDragView`, `PageCard`: window pieces features can use.

## Dependencies

AppShell may import BrowserCore, EngineKit (the `EngineKit` product only) and
DesignSystem. It never imports a feature module: features depend on AppShell,
so the app target installs them in `App/Sources/Features.swift`. Its public
registries are frozen from feature branches; changes go through
`docs/requests/`.

## Tests

```sh
cd Packages/AppShell && swift test
```

The tests use `FakeEngine` and an in-memory store. They cover the registries,
menu building, address parsing, window and sidebar layout, the Library,
external link routing, multiple windows, and `TabManager`: tabs, spaces, favorites, events,
persistence and restore.

## More

- [Phase 3: App shell and TabManager](../../docs/phases/03-app-shell.md)
- [Architecture](../../docs/ARCHITECTURE.md)
