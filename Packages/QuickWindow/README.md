# QuickWindow

Quick Window, Peek and the "open links from other apps" setting. QuickWindow is
a feature module: it plugs into AppShell's external link router and tab event
hooks.

## What it does

- **Quick Window**: a small window (900×650) for one link from another app.
  - It is an ordinary window, so other apps can come in front of it. Further
    windows cascade.
  - A slim bar shows the domain (which is also an address field), a Copy URL
    button and an "Open in <Space>" split button. The label moves the page into
    the current space; the chevron lists every space.
  - ⌘O moves the live page into the current space as its top Today tab, without
    reloading it. ⌘W closes the window and leaves the main window's tabs alone.
  - Closing the window puts the page in the archive.
  - ⌥⌘N opens an empty Quick Window with its address field focused.
- **Peek**: a preview card over the page.
  - A click from a pinned tab, or from a tab on a Favorite's site, to another
    site opens a Peek instead of navigating. This covers same-tab links and links
    that ask for a new tab.
  - ⇧-click peeks at any web link from a sidebar tab.
  - Redirects, scripted navigations and ⌘-clicks never peek.
  - Gmail's `google.com/url?q=…` links count as the site they lead to.
  - The card fills 85% of the page over a dimmed backdrop, with the domain,
    "Open as Tab" and a close button. Esc or a click on the backdrop closes it.
    Switching tab or space closes it too. A new Peek replaces an open one.
- **Settings → Links**: where links from other apps open (a Quick Window, the
  current space, or a named space), and a toggle to turn Peek off.

Saved settings and routing rules still store the Quick Window as `littleArc`,
for compatibility with data written before the rename.

## Main types

- `QuickWindowFeature` (`id = "quick-window"`). It registers:
  - command `quickWindow.new`, "New Quick Window", ⌥⌘N, in the File menu;
  - settings pane `links` ("Links");
  - an external link rule `quick-window` at order 1000 (the user's default), and
    `registry.externalLinks.presentQuickWindow`;
  - the `shouldNavigate` and `peek` hooks on `TabManager.eventHooks`.

Internal types:

- `QuickWindowComponents`: everything the feature owns for one shell.
- `QuickWindowController`, `QuickWindowPanel`, `QuickWindowBar`: the window.
- `PeekView`: the Peek card.
- `PeekPolicy`: decides which clicks peek (site matching, Gmail redirects).
- `ExternalLinkTarget`: the stored "open links from other apps in" choice.

## Dependencies

QuickWindow may import BrowserCore, EngineKit (public protocols only), AppShell
(registries, `TabManager`, `OverlayHost`) and DesignSystem. It never imports
another feature module. Its pages are detached engine tabs from
`TabManager.makeDetachedTab`, moved into a space with `TabManager.adopt`.

## Tests

```sh
cd Packages/QuickWindow && swift test
```

The tests cover the Peek policy, external link routing and its stored setting
name, moving a Quick Window's page into a space or archiving it on close, the
"Open in" button and menu, ⌘O and ⌘W handling, and Peek from pinned tabs,
Favorites and ⇧-click.

## More

- [Phase 11: Quick Window, Peek, default browser](../../docs/phases/11-quick-window.md)
- [Requests from Phase 11](../../docs/requests/11-quick-window.md)
- [Architecture](../../docs/ARCHITECTURE.md)
