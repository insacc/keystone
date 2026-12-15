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

**Extensions: not supported (documented)**
- Per docs/ENGINE_SPIKE.md, CEF 158 forces the Alloy runtime for browsers embedded in our NSViews, and Alloy has no extension API. Web Store extensions could only run in CEF's own Chrome-style windows, not in our tabs.
- So no extension UI. The Content Blocking settings pane explains this and points to password managers' desktop autofill (1Password, Bitwarden, macOS Passwords).
- Full extension support would need a custom Chromium build, which is out of scope.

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
- **Settings › Content Blocking**: global switch, list status (rule count, last update, Update Now, errors), sites where blocking is off (with Remove), and the extensions note.

**Shared plumbing added for this phase** (separate commits)
- AppShell (Phase 3 branch): `registry.urlBarAccessories`, leading and trailing controls in the URL bar.
- Sidebar (Phase 5 branch): renders them inside one rounded URL bar background.
- Essentials (Phase 9 branch): saves permission changes made anywhere.

## How to test

```sh
(cd Packages/Protection/AdblockFFI && cargo test --release)
cd Packages/Protection && swift test      # 13 tests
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

Manual acceptance (real window):
1. Open a news site, for example cnn.com or theverge.com. Ads are gone, and the shield shows a count that grows as the page loads.
2. Click the lock, then turn "Block ads and trackers" off. The page reloads with ads and the shield is slashed. Turn it back on.
3. In site controls, change a permission or the zoom; it takes effect. Clear Cookies and Reload signs you out of that site only.
4. Settings › Content Blocking shows about 100k rules and the update date. Update Now works.
5. Extensions: the settings pane explains why they aren't supported.

## Left for later

- Scriptlet injection (`+js(...)` rules) and procedural cosmetic filters. These need adblock-rust's resources (uBlock's resources.json) and a document-start script hook in EngineKit.
- Cosmetic CSS is inserted after the URL is known, so a brief flash of ad containers is possible on slow pages. A document-start style hook in EngineKit would fix it.
- Certificate details in site controls need an EngineKit API for the page's SSL status.

No requests filed in this phase. The URL bar accessory registry was added directly on the Phase 3 branch, which owns AppShell's registries.
