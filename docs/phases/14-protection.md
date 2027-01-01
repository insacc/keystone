# Phase 14: Ad blocking, extensions, site controls

## What was built (Packages/Protection)

**Ad and tracker blocking with Brave's adblock-rust**
- Rust FFI crate `Packages/Protection/AdblockFFI`:
  - adblock 0.13.7, without the `single-thread` feature, so the engine is `Send + Sync` (checked at compile time).
  - C header `include/adblock_ffi.h`. It exposes compile, (de)serialize, network check, per-URL cosmetic resources and generic class/id selectors.
  - Rust unit test: `cargo test` in that folder.
- `scripts/build-adblock.sh` (in the module) builds the crate for arm64 (release, LTO) and wraps it in `Vendor/AdblockFFI.xcframework`, about 9 MB.
  - Package.swift uses that as a binary target. The output is gitignored.
  - `--if-needed` rebuilds only when the sources changed.
  - `scripts/check.sh` (new "Native libraries" stage) and `make project` (new `make native`) run it, so a fresh checkout needs only Rust installed.
- `AdblockEngine`: the Swift wrapper.
- `ContentBlocker`: EngineKit's `RequestFilter`.
  - Thread-safe: an unfair lock guards only a snapshot copy or a counter bump; matching runs outside it on an immutable engine.
  - Counts blocked requests per tab; a main-frame request resets the count.
  - Honours the per-site allowlist (host without www.) and the global switch.
  - Only touches http(s) and ws(s) requests.
  - Stress-tested with 8,000 concurrent decisions.
- `FilterLists`: EasyList and EasyPrivacy.
  - Downloaded to `~/Library/Caches/Keystone/Protection`.
  - The compiled engine is cached as `engine.dat`. The next launch deserializes it in milliseconds instead of re-parsing.
  - Lists refresh weekly in the background (checked every 6 hours) or with Update Now. A failed download keeps the previous lists.
- Cosmetic filtering, applied per page via `insertCSS`:
  - Site-specific hide selectors as soon as the page URL is known.
  - Generic class/id selectors after load: a script collects the page's classes and ids, and adblock-rust returns the matching rules.
  - Respects `generichide` and exception rules. The CSS is removed on navigation.

**Chrome extensions from the Web Store** (added 2026-12-15)
- An earlier version of this phase called extensions impossible. A test showed that Chromium's `--load-extension` switch works in our embedded tabs; results and limits are in docs/ENGINE_SPIKE.md.
- **Settings › Extensions**: add by Web Store link or ID, turn on or off, remove. "Extensions…" in the app menu (so also in Help search and the command bar) opens it. Changes apply the next time Keystone opens, and the pane says so.
- `ExtensionPackage` downloads the CRX3 file, checks that a public key in it matches the ID, unpacks it with `/usr/bin/unzip` and checks the manifest (Manifest V3 only; no themes or Chrome apps). It writes the key into the manifest so the extension keeps its Web Store ID.
  - The package signature is not verified: authenticity rests on HTTPS to Google.
  - The download address is not a documented public API.
- `ExtensionLibrary` keeps `<data directory>/Extensions`: `extensions.json` plus `<id>/<version>` folders. `prepareForLaunch()` is the only code that deletes installed files, because Chromium uses them while the app runs. `main.swift` calls it before the engine starts.
- `ExtensionsController` reads localized actions and icons off the main actor from the enabled launch snapshot. The URL bar shows the first action and a menu for the rest. Changes wait for restart.
- `ExtensionPopupController` hosts a validated `chrome-extension://` popup in a detached browser in the current space, checks its origin and runtime ID, and sizes a child panel up to 800 × 600. It does not navigate the active tab.
- **"Add to Keystone" in the URL bar** (`WebStoreButton`) on Web Store detail pages. The store's own "Add to Chrome" button stays disabled because Keystone's tabs have no `chrome.webstorePrivate`, so the store shows "Switch to Chrome". The button installs through `ExtensionsController.add(_:)`, shows "Adding…" and then "Added" (which opens Settings › Extensions), and shows a popover with the reason when the install fails. The labels are short ("Add", "Adding…", "Added") so they fit the sidebar's URL bar at its default width; the button keeps its full width (the URL field shrinks instead), so a label is never cut to "Ad…". The tooltip ("Install this extension in Keystone") and the accessibility label ("Add extension to Keystone") carry the full wording. The label is a plain icon-and-text HStack like the shield's; a `ViewThatFits` inside the button label hid the button from the accessibility tree and dropped "Added" to icon-only.
- EngineKit: `EngineConfig.extensionPaths`. AppShell: `Shell.showSettings(pane:)`.

**Site controls** (the icon at the left of the URL bar: a lock, or a warning on http)
- A native popover showing:
  - Connection security.
  - The ad blocker switch for this site, with the page's blocked count.
  - This site's permissions (Allow / Block / Ask), edited live in the engine's `PermissionStore`. Essentials saves them; see commit a353971.
  - Zoom −/%/+ (through Essentials' zoom commands, when installed).
  - "Clear Cookies and Reload", which deletes only this site's cookies.
- With no page open, the icon is a slider and opens Settings (`app.settings`) instead.
- **Shield** at the right of the URL bar: the blocked count for the page, or a slashed shield when blocking is off for the site. It opens the same popover.
- Command "Toggle Ad Blocking for This Site" (View menu and command bar).
- **Settings › Content Blocking**: global switch, list status (rule count, last update, Update Now, errors), and sites where blocking is off (with Remove).

**Shared plumbing added for this phase** (separate commits)
- AppShell (Phase 3 branch): `registry.urlBarAccessories`, leading and trailing controls in the URL bar.
- Sidebar (Phase 5 branch): renders them inside one rounded URL bar background.
- Essentials (Phase 9 branch): saves permission changes made anywhere.

## How to test

```sh
(cd Packages/Protection/AdblockFFI && cargo test --release)
cd Packages/Protection && swift test
scripts/check.sh
```

The Swift tests cover:
- Blocking, exceptions and `$image` type matching.
- Serialization round trip and garbage input.
- Site-specific and generic cosmetics.
- Per-tab counts and reset on navigation.
- Allowlist (www. ignored) and the global switch.
- Concurrency.
- Download, cache and weekly refresh, including a failed refresh keeping the cache.
- Feature installation: the filter is set on the engine, and the URL bar accessories, settings pane and command are registered.
- CSS injected per page and none on an allowlisted site.
- Clear cookies only for the site.
- The global switch is persisted.
- Permission origins.
- Extensions: IDs and links, damaged or mismatched packages, install, update, removal, launch clean-up, a comma in the path.

Manual acceptance (real window):
1. Open a news site, for example cnn.com or theverge.com. Ads are gone, and the shield shows a count that grows as the page loads.
2. Click the lock, then turn "Block ads and trackers" off. The page reloads with ads and the shield is slashed. Turn it back on.
3. In site controls, change a permission or the zoom; it takes effect. Clear Cookies and Reload signs you out of that site only.
4. Settings › Content Blocking shows about 100k rules and the update date. Update Now works.
5. Help menu, type "extensions", choose "Extensions…": Settings opens on the Extensions pane, also when it was already open on another one.
6. Add Dark Reader by its Web Store link. Its name, version and the restart message appear. Quit and reopen: light pages are dark in spaces with different profiles. Turn it off and reopen: they are light again.
7. Remove it and reopen: `<data directory>/Extensions` has no folder for it.
8. Open `https://chromewebstore.google.com/detail/dark-reader/eimadpbcbfnmbkopoojfekhnkhdbieeh`. At the default sidebar width the URL bar shows "Add" in full (not "Ad…"), and Accessibility Inspector lists an "Add extension to Keystone" button in the URL bar. Click it: it shows "Adding…", then "Added" (with its text, not just a checkmark). Settings › Extensions lists Dark Reader with the restart message. Reopen the page with Dark Reader already installed: it shows "Added" right away.

9. Restart with two extensions declaring actions. Check the first icon and tooltip, overflow menu, and declared popup interaction in a small window. Confirm the page and sidebar tabs stay unchanged. Try Escape, outside click, repeated activation, switching spaces, and closing the owning window. Check that missing popups and click-only actions explain their limitations. Disable both and restart: no buttons or extra spacing remain.

## Left for later

- Extensions: native action clicks, dynamic popups, active-tab integration, automatic updates, unpacked folders, the store's own "Add to Chrome" button (Keystone shows its own button in the URL bar instead), and a different set per profile.
- Extensions: `chrome.tabs.query` finds no tabs, and data an extension stored in a profile stays after it is removed.
- Scriptlet injection (`+js(...)` rules) and procedural cosmetic filters. These need adblock-rust's resources (uBlock's resources.json) and a document-start script hook in EngineKit.
- Cosmetic CSS is inserted after the URL is known, so a brief flash of ad containers is possible on slow pages. A document-start style hook in EngineKit would fix it.
- Certificate details in site controls need an EngineKit API for the page's SSL status.

Native action dispatch requested in `docs/requests/14-protection.md`. The URL bar accessory registry was added directly on the Phase 3 branch, which owns AppShell's registries.

Popup integration tests live in `ExtensionPopupTests.swift` because `ExtensionsTests.swift`
already has 393 lines and merging them exceeds SwiftLint’s strict 400-line limit.
They attach an offscreen owner to exercise real child panels during dismissal and resize.
