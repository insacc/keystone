# Phase 11: Quick Window, Peek, default browser

Quick Window was called Little Arc while it was built (later "Keystone Mini").
Saved settings and Air Traffic Control rules still store it as `littleArc`.

## What was built

**Default browser.**
- `App/Info.plist` registers `http`/`https` (`CFBundleURLTypes`) and HTML
  documents (`public.html`, `public.xhtml`).
- `AppDelegate.application(_:open:)` turns every URL into an
  `ExternalLink`, recording the sending app's bundle ID from the Apple
  Event. Links that arrive before the shell exists are queued, and
  `Shell.openExternal` holds links until the store is loaded and the window
  is up.
- General settings has a "Make Keystone my default browser" button
  (`NSWorkspace.setDefaultApplication`; macOS asks the user to confirm). It
  turns into a status line once Keystone is the default.

**Routing hook for Phase 16.** `registry.externalLinks`
(`ExternalLinkRouter`) asks its rules in order. The lowest order goes
first, and the first rule that answers wins. Without an answer the link
opens in the current space. Quick Window registers the user's default at
order 1000 and installs `presentQuickWindow`. Air Traffic Control can add its
rules with a lower order.

**Quick Window.**
- A 900×650 window, centred, with each further window cascading. It is an
  ordinary window: it opens in front, and other apps can cover it.
- A slim bar shows:
  - the domain, which doubles as an address field;
  - a copy-URL button;
  - "Open in <Space>", a split button. Clicking the label moves the page into
    the current space straight away; the chevron opens a menu listing the
    spaces. The label follows the active space's name.
- ⌘O, handled by the window itself so the global Open File keeps ⌘O
  elsewhere, moves the live page into the current space as the top Today
  tab. The page is not reloaded.
- Closing the window records the page in the archive (reason `closed`).
- ⌘W, also handled by the window itself, closes the Quick Window and
  leaves the main window's tabs alone.
- ⌥⌘N opens an empty Quick Window with its address field focused.
  - Until a page is loaded, "Open in <Space>" and ⌘O do nothing and the
    window stays open.
  - New Folder moved to ⌥⇧⌘N (Phase 5 commit).
  - The address field stands in for the command bar inside a Quick Window,
    because the command bar belongs to the main window and lives in
    another feature module.

**Peek.**
- Two hooks feed it: `TabEventHooks.shouldNavigate` for same-tab
  navigations, and `TabEventHooks.peek` for clicks that ask for a new tab
  (`target=_blank`, ⇧-click). Air Traffic Control's `newTab` hook runs before
  `peek`, so a matching in-app rule wins.
- What a click does:

  | Click | Opener | Result |
  |---|---|---|
  | Plain click, same-tab or `target=_blank`, to another site | Pinned tab or Favorite's site | Peek |
  | Plain click to the same site | Any | Opens as usual |
  | Plain click | Other Today tab | Opens as usual |
  | ⇧-click, any `http`/`https` link | Any sidebar tab | Peek |
  | ⌘-click, ⌘⇧-click, middle-click | Any | New tab |

- "Another site" means a different registrable domain, so
  mail.google.com → docs.google.com is the same site. Redirects and scripted
  navigations never peek.
- Gmail sends clicks through `https://www.google.com/url?q=…`. The policy
  compares the site in `q` (or `url`) instead of google.com; the Peek still
  loads the original link. Other redirect wrappers are not unwrapped.
- Favorites are observed, so a new one counts without a relaunch.
- A new Peek replaces an open one. Switching tab or space closes the Peek;
  focusing another Split View pane does not.
- The Peek is an overlay panel covering the page:
  - a dimmed backdrop;
  - a rounded card of 85% × 85%;
  - the domain, "Open as Tab" (moves the page into the space) and a close
    button.
- Esc (even while the page inside has focus) or a click on the backdrop
  closes it.
- Settings → Links → "Peek links from pinned tabs and Favorites" turns it
  off, ⇧-click included (it then opens a new tab).

**Settings → Links.** "Open links from other apps in": a Quick Window, the
current space, or a named space.

AppShell support (Phase 3 commit, on main):
- `ExternalLinkRouter`;
- `Shell.openExternal`;
- `TabManager.makeDetachedTab` / `adopt` / `sidebarItemID(for:)`;
- `TabEventHooks.shouldNavigate`;
- `TabEventHooks.peek` (added later, see `docs/requests/11-quick-window.md`);
- the default-browser row.

## How to test

```sh
cd Packages/QuickWindow && swift test    # policy, routing, Quick Window, Peek
cd Packages/AppShell && swift test       # router order, detached tabs, adopt
scripts/check.sh
```

Manual (acceptance):

1. Run the built app once from `/Applications` or the build folder, open
   Settings → General and click "Make Keystone my default browser". Confirm
   macOS's prompt.
2. Click a link in Slack or Mail: a Quick Window opens. Click the
   "Open in <Space>" label or press ⌘O: the page appears at the top of Today
   in the current space, and is visible and fills the page area in the main
   window. Repeat with another space from the chevron's menu.
   Close another Quick Window: its page is in the archive.
3. Pin a Gmail tab and click a link in an email to another site: a Peek
   card opens over Gmail. Press Esc, or click "Open as Tab".
4. ⌥⌘N: an empty Quick Window; type an address and press Return.

Manual (Peek), with a scratch profile:

```sh
make build
KEYSTONE_DATA_DIR=/tmp/keystone-peek build/DerivedData/Build/Products/Debug/Keystone.app/Contents/MacOS/Keystone
```

1. In a pinned tab, click a cross-site `target=_blank` link: a Peek opens and
   no tab is added to the sidebar.
2. In a pinned tab, click a cross-site same-tab link: a Peek opens and the
   pinned page stays where it was.
3. In a pinned Gmail tab, click an external link in an email: the Peek ends
   up on the real site.
4. Add a Favorite, then click a cross-site link on that site: a Peek opens
   without relaunching.
5. ⇧-click a link, same-site included, in an ordinary Today tab: a Peek opens.
6. ⌘-click, ⌘⇧-click, middle-click and "Open Link in New Tab" in a pinned
   tab: each opens a tab.
7. Plain-click links in an ordinary Today tab: no Peek.
8. Esc, the close button and a click on the backdrop each close the Peek.
   "Open as Tab" moves the page into the space without reloading it.
9. Switch tab or space with a Peek open: it closes, and the next qualifying
   click opens a new one.
10. Turn the toggle in Settings → Links off: no click opens a Peek, and
    ⇧-click opens a new tab.

## What is left

- Real-app checks with Slack, Mail and Gmail have not been run here: the
  sandbox has no network and cannot change the default browser.
- Peek uses a short public-suffix list, not the full Public Suffix List.
- Links opened from other apps while Keystone is closed wait for the
  window, so the main window also appears behind the Quick Window.
