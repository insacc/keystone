# Protection

Feature module for ad and tracker blocking, the URL bar's site controls, and
Chrome extensions installed from the Chrome Web Store.

## What it does

- **Ad and tracker blocking** with Brave's adblock-rust and the EasyList and
  EasyPrivacy lists. Only http(s) and ws(s) requests are checked. Blocked
  requests are counted per tab; the count resets on navigation.
- **Cosmetic filtering.** Site-specific hide selectors are injected as CSS once
  a page's URL is known; generic class and id selectors after it loads.
  `generichide` and exception rules are respected.
- **Per-site switch and global switch.** Blocking can be turned off for one
  site (host without www.) or everywhere.
- **Site controls.** The icon at the left of the URL bar (a lock, or a warning
  on http) opens a popover with connection security, the site's blocking
  switch and count, its permissions (Allow / Block / Ask), zoom, and "Clear
  Cookies and Reload" for that site only. With no page open it opens Settings.
- **Shield.** The icon at the right of the URL bar shows the page's blocked
  count, or a slashed shield when blocking is off for the site.
- **Extensions.** Add a Chrome extension by Web Store link or id, turn it on or
  off, or remove it. Only Manifest V3 extensions are accepted. Changes apply
  the next time Keystone opens. Toolbar buttons and popups are not supported.

## Main types

- `ProtectionFeature`: the `KeystoneFeature` (id `protection`). It registers:
  - the URL bar accessories `protection.siteControls` (leading) and
    `protection.shield` (trailing);
  - the settings pane `protection` ("Content Blocking": global switch, list
    status, Update Now, sites where blocking is off);
  - the command `protection.toggleSite` ("Toggle Ad Blocking for This Site",
    View menu, no shortcut);
  - only when created with a `dataDirectory`: the command `extensions.show`
    ("Extensions…", app menu) and the settings pane `extensions`.
  - It also sets the engine's `requestFilter`.
- `ProtectionController`: settings (`protection.enabled`,
  `protection.allowlist`), cosmetic CSS per page, list refresh.
- `ContentBlocker`: EngineKit's `RequestFilter`. `decide` runs on the engine's
  IO threads, so its state sits behind a lock.
- `AdblockEngine`: the Swift wrapper over the AdblockFFI C interface.
- `FilterLists`: downloads, caches and refreshes the filter lists.
- `ExtensionLibrary`, `InstalledExtension`: `<data directory>/Extensions`
  (`extensions.json` plus `<id>/<version>` folders). `prepareForLaunch()`, called
  by the app before the engine starts, is the only code that deletes files.
- `ExtensionPackage`: downloads a CRX3 package, checks that a public key in it
  matches the id, unpacks it and checks the manifest. The package signature
  itself is not verified.
- `ExtensionsController`, `ExtensionsSettingsView`, `SiteControlsView`,
  `ProtectionSettingsView`: pane and popover state and views.

## Dependencies

- May import BrowserCore, EngineKit (public protocols only), AppShell and
  DesignSystem. Must not import any other feature module, or `EngineKitCEF`.
  Site controls run the zoom commands by id (`zoom.in`, `zoom.out`) through the
  command registry, without importing Essentials.
- **AdblockFFI** is a small Rust crate in `AdblockFFI/` that wraps
  [adblock-rust](https://github.com/brave/adblock-rust) (0.13.7) behind the C
  header `AdblockFFI/include/adblock_ffi.h`.
  `scripts/build-adblock.sh` builds it for arm64 and wraps it in
  `Vendor/AdblockFFI.xcframework`, which `Package.swift` uses as a binary
  target. The output is gitignored. Building needs a Rust toolchain
  (https://rustup.rs). `make project` and `scripts/check.sh` run it with
  `--if-needed`; run it yourself before `swift test` in a fresh checkout.
- **Filter lists are not bundled.** EasyList and EasyPrivacy are downloaded at
  runtime from easylist.to into `~/Library/Caches/Keystone/Protection`. The
  compiled engine is cached there as `engine.dat`. Lists refresh weekly
  (checked every 6 hours) or with Update Now; a failed download keeps the old
  lists.

## Tests

```sh
Packages/Protection/scripts/build-adblock.sh --if-needed
cd Packages/Protection && swift test
(cd Packages/Protection/AdblockFFI && cargo test --release)   # the Rust crate
```

The tests cover blocking and exceptions, serialization, cosmetic filters,
per-tab counts, the allowlist and global switch, concurrent decisions, list
download and caching (with a fake downloader), feature registration, cosmetic
CSS per page, clearing cookies, permission origins, and extension install,
update, removal and launch clean-up.

## More

- [Phase 14: Ad blocking, extensions, site controls](../../docs/phases/14-protection.md)
- [Architecture](../../docs/ARCHITECTURE.md)
