# Phase 11: Little Arc, Peek, default browser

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
opens in the current space. Little Arc registers the user's default at
order 1000 and installs `presentLittleArc`. Air Traffic Control can add its
rules with a lower order.

**Little Arc.**
- A floating 900×650 window, centred, with each further window cascading.
- A slim bar shows:
  - the domain, which doubles as an address field;
  - a copy-URL button;
  - "Open in <Space>", a pull-down listing the current space and every
    other space.
- ⌘O, handled by the window itself so the global Open File keeps ⌘O
  elsewhere, moves the live page into the current space as the top Today
  tab. The page is not reloaded.
- Closing the window records the page in the archive (reason `closed`).
- ⌥⌘N opens an empty Little Arc with its address field focused.
  - New Folder moved to ⌥⇧⌘N (Phase 5 commit).
  - The address field stands in for the command bar inside Little Arc,
    because the command bar belongs to the main window and lives in
    another feature module.

**Peek.**
- Uses the new `TabEventHooks.shouldNavigate`.
- A click (user gesture, not a redirect) in a pinned tab, or in a tab on a
  Favorite's site, that goes to a different site is cancelled and shown in
  a Peek. "Different site" means a different registrable domain, so
  mail.google.com → docs.google.com stays in the tab.
- The Peek is an overlay panel covering the page:
  - a dimmed backdrop;
  - a rounded card of 85% × 85%;
  - the domain, "Open as Tab" (moves the page into the space) and a close
    button.
- Esc (even while the page inside has focus) or a click on the backdrop
  closes it.
- Settings → Links → "Peek links from pinned tabs and Favorites" turns it
  off.

**Settings → Links.** "Open links from other apps in": Little Arc, the
current space, or a named space.

AppShell support (Phase 3 commit, on main):
- `ExternalLinkRouter`;
- `Shell.openExternal`;
- `TabManager.makeDetachedTab` / `adopt` / `sidebarItemID(for:)`;
- `TabEventHooks.shouldNavigate`;
- the default-browser row.

## How to test

```sh
cd Packages/LittleArc && swift test      # policy, routing, Little Arc, Peek
cd Packages/AppShell && swift test       # router order, detached tabs, adopt
scripts/check.sh
```

Manual (acceptance):

1. Run the built app once from `/Applications` or the build folder, open
   Settings → General and click "Make Keystone my default browser". Confirm
   macOS's prompt.
2. Click a link in Slack or Mail: a Little Arc window opens. Use "Open in"
   or press ⌘O: the page appears at the top of Today in the current space.
   Close another Little Arc: its page is in the archive.
3. Pin a Gmail tab and click a link in an email to another site: a Peek
   card opens over Gmail. Press Esc, or click "Open as Tab".
4. ⌥⌘N: an empty Little Arc; type an address and press Return.

## What is left

- Real-app checks with Slack, Mail and Gmail have not been run here: the
  sandbox has no network and cannot change the default browser.
- Peek uses a short public-suffix list, not the full Public Suffix List.
- Links opened from other apps while Keystone is closed wait for the
  window, so the main window also appears behind the Little Arc.
