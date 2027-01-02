# Phase 2: EngineKit

## Browser passkeys

Cross-origin registration requires both delegated permission and transient user activation. The shim validates BufferSource inputs before dispatch.

Scope exception: `CEFTab.swift` exposes `hidden` as `private(set)` so the separate `CEFTab+Passkeys.swift` extension can reject background tabs even when their shared window is visible. Only `CEFTab` can change the flag; no public API changed.

Alloy cannot present Chromium’s authenticator dialog. Blink WebAuth stays disabled. With the signed browser entitlement, EngineKit enables a renderer shim backed by AuthenticationServices (including hybrid phone sign-in); otherwise the original fast rejection shim stays installed. No profile is needed for the demo’s integration-only stub.

The renderer captures the origin and permissions policy, retains callbacks per V8 context and drops them on release. KSClient verifies frame origins, supplies ancestor metadata and cancels routes on navigation, process loss or close. EngineKitCEF admits one visible-tab request at a time. The independent Passkeys target validates relying parties and extracts ES256 keys from attestation data. Parent domains require Chromium’s cookie-domain check in a separate memory-only context. Removing an iframe drops its reply but need not dismiss a sheet. Page timeouts, conditional UI, related origins, PRF, large blob and appid are not implemented. Security keys require macOS 14.4.

Run `swift test --package-path Packages/EngineKit --filter Passkey` for Swift and JavaScriptCore coverage. In an available GUI session `scripts/engine-test.sh` covers local HTTP, frame policy, public suffixes, contention and cancellation with the stub. Otherwise use `KEYSTONE_SKIP_ENGINE_TEST=1 scripts/check.sh`. In an ad-hoc build check an HTTPS page: `typeof PublicKeyCredential` is `undefined`, and `navigator.credentials.get({publicKey:{challenge:new Uint8Array(32)}})` rejects immediately with NotAllowedError without UI. Apple approval and the signed-device checks in [RELEASE.md](../../RELEASE.md) remain necessary. No shared API requests.

## What was built

**Product `EngineKit`** (pure Swift, no CEF; what features and AppShell import):

- `Engine` (start/shutdown, profiles, request filter), `EngineConfig`, `EngineError`.
- `EngineProfile` (isolated storage, `makeTab`, `clearData`, `CookieStore`,
  `PermissionStore`).
- `EngineTab`: stable `TabID` and `view`, `TabState` value snapshots plus
  `stateUpdates()` streams, navigation, find, zoom, `executeJavaScript`
  (promises awaited, `userGesture:`), `insertCSS`/`removeCSS` (persist across
  navigations), snapshots, DevTools, print, edit commands, mute, picture-in-picture,
  hidden/visible, `unload()`/`restore()` (same view), `close()`.
- `EngineTabDelegate` (all optional): new-tab requests, popups (real tabs that
  keep `window.opener`), `shouldNavigate` (allow/cancel/open in new tab),
  context menu as an `NSMenu`, permissions (stored decision first), downloads,
  HTTP auth, JS dialogs, file chooser, fullscreen, crashes, console, media session.
- `RequestFilter`: called on CEF's IO thread for every request (Protection uses it).
- `FakeEngine` / `FakeProfile` / `FakeTab` / `FakeDownload`: in-memory engine.
  Fake views show title + URL; every event has a `simulate…` method.
- `StateBroadcaster`: multi-subscriber `AsyncStream` helper.

**Product `EngineKitCEF`** (apps only):

- `CEFBridge` (Objective-C++, `KS*` classes): `KSApplication` (CefAppProtocol,
  quit closes browsers first), `KSEngine`, `KSProfile` (request context +
  cookies), `KSBrowserView` (one browser as a child view; one `CefClient`
  implementing life span, display, load, request, download, permission,
  context menu, JS dialog, file dialog, find and DevTools observer handlers).
- Swift adapters: `CEFEngine.shared`, `CEFProfile`, `CEFTab`, `CEFDownload`,
  native fallbacks for dialogs and file panels.
- JS evaluation, CSS injection and snapshots use the DevTools protocol
  (`Runtime.evaluate`, `Page.addScriptToEvaluateOnNewDocument`,
  `Page.captureScreenshot`); audible/video state comes from an injected media
  monitor reporting through tokenised console messages.

**Quit**

`KSApp` supplies a default CEF client so Chromium-created browsers (including
extension windows) join the same registry as tabs. Chromium still owns their
native close handling. After saving state and DevTools preferences, quit hides
all windows before closing browsers, so the empty page area never shows.
Browsers created during quit close immediately. The last-resort exit remains:
5 seconds after requesting loop exit or 20 seconds from quit, whichever comes first.

**Docked DevTools (⌥⌘I)**

CEF has no docked DevTools (its `ShowDevTools` into a client view hits a fatal
CHECK in CEF 158), so EngineKit rebuilds the part Chrome keeps in its own
window layer:

- `KSDevToolsFrontend` (CEFBridge) loads Chrome's bundled DevTools page
  (`devtools://devtools/bundled/devtools_app.html?can_dock=true`) in a second
  Alloy browser, in a view behind the page inside the tab's `KSBrowserView`.
  The page's view sits on top at the rectangle DevTools asks for
  (`setInspectedPageBounds`), so DevTools' own splitter, "Dock side" menu
  (right, bottom, left, undocked window) and close button work as in Chrome.
- `Helper/DevToolsHostBinding.mm` gives that page the native `DevToolsHost`
  object and runs `devtools_compatibility.js` before its scripts, only in
  browsers created with `ks.devtoolsFrontend` and only on `devtools://devtools/`.
  Embedder messages come back as `ks.devtools.*` process messages; the browser
  calls `DevToolsAPI[method](...)` with `ks.devtools.call`.
- Protocol traffic uses a flattened session (`Target.attachToTarget`) over the
  existing `CefDevToolsMessageObserver`; no remote-debugging port. Messages on
  flattened sessions never reach EngineKit's own `executeDevToolsMethod:` calls,
  which use the root session. Closing DevTools detaches the session, which resets
  breakpoints, emulation and overlays.
- DevTools preferences (dock side, split sizes) are shared by every tab of a
  profile and kept in `DevToolsPreferences.json` in the profile folder.
- Not done: ⌥⌘J / ⌥⌘C, and Inspect Element selecting the clicked node (it opens
  DevTools). Source maps are fetched with an ephemeral `NSURLSession`, so they do
  not get the profile's cookies.

**AAC audio (YouTube live streams)**

The official CEF builds cannot decode AAC, which many live streams use for all
their audio. They can decode FLAC, and macOS can decode AAC, so the renderer
helper converts one into the other:

- `Helper/AACShim.h`: a script that runs in every frame before the page's own.
  It wraps Media Source Extensions, so an AAC `SourceBuffer` is really a FLAC
  one and appended AAC is converted on the way in. It does nothing in a CEF
  build that has its own AAC decoder.
- `Sources/AACTranscoder`: fragmented MP4 with AAC in, fragmented MP4 with FLAC
  out, one FLAC frame per AAC packet, so timestamps stay exact. AudioToolbox
  decodes. Compiled into the helpers by `project.yml`, and a package target so
  it has unit tests.
- Everything a page sends is parsed and decoded in the sandboxed renderer. The
  sandbox blocks loading macOS's decoder but not using it, so the helper's
  `main` loads it before entering the sandbox (about 4 ms and 2 MB per renderer).

**Apps and tooling**

- `Packages/EngineKit/Helper`: helper `main` with the macOS sandbox on.
- `project.yml`: `CEFHelper` target template; Keystone gets its five helpers
  and the embed phase; new `EngineKitDemo` app (+ helpers).
- `App/Sources/main.swift` starts CEF and runs its message loop.
- `scripts/embed-cef.sh` (moved from the spike, generic over `PRODUCT_NAME`),
  `scripts/engine-test.sh`, `make demo`, `make engine-test`.
  `scripts/engine-test.sh` launches the demo with `--test-type`: without it, Chromium's Mac
  teardown watchdog (`chrome/browser/shutdown_watchdog_mac.cc`) terminates the process with
  exit 2 when `CefShutdown()` takes over 10 s, which happens when the machine is busy.
- `check.sh`: runs the integration test; fails if any module other than
  EngineKit imports `EngineKitCEF`/`CEFBridge`.

## How to test

```sh
make demo                          # window + one tab (Wikipedia), every event on stdout
make demo URL=https://example.org  # any start page
make engine-test                   # real-Chromium checks against Demo/Resources/fixture.html
swift test --package-path Packages/EngineKit   # contract tests on FakeEngine, AAC transcoder tests
scripts/check.sh
```

The integration test covers: load + title, JS values/promises/exceptions,
console delegate, CSS insert/persist across navigation/remove, find counts,
snapshot, zoom, request filter blocking, `shouldNavigate` cancel and
open-in-new-tab, `window.open` → new tab, popup with `window.opener` closing
via `window.close()`, confirm/prompt through the delegate, a download to a
chosen folder, cookies set/read/delete, AAC playback through Media Source
Extensions, video detection + picture-in-picture,
unload/restore with view identity, close finishing the state stream. Verified
by hand: Keystone.app and EngineKitDemo launch and quit cleanly (exit 0), and
renderer helpers run with `--seatbelt-client` (sandboxed).

The integration run loads a temporary extension that opens a popup. After the
fixture tab closes, the popup must still count as a live browser. Quit must hide
all windows synchronously and return from the message loop within 4 seconds
(excluding `CefShutdown`). A separate demo process stalls its main thread to
verify the deadline logs the failure and exits 1 before the production fallback.

Manual quit check: open several tabs, quit with ⌘Q or from the Dock and check
that all windows disappear immediately without a gray page. Reopen Keystone
and verify the same tabs return and the selected page loads. Check Restart to
Update once both the fixed version and its successor are available.

Manual (needs a person): right-click menu, camera/mic prompt, HTTP auth, file
upload panel, fullscreen video, printing, and DevTools: ⌥⌘I opens it docked
and closes it again, splitter and dock side (including undocked) work and survive a
relaunch, per-tab DevTools follow tab switches, Console/Sources/Network, right-click
menus, "Save all as HAR". `scripts/ui-tour.sh` (step `devtools`) opens it hidden.

## Known limits

- Zoom: Chromium keeps zoom per host, so tabs on the same site share it.
- Media monitor and CSS injection cover the main frame (and same-process
  frames); cross-origin iframes (e.g. embedded YouTube) are not observed.
- `siteStorage` clearing works per origin open in a tab (`Storage.clearDataForOrigin`).
- Favicons are fetched with `DownloadImage` and delivered as PNG data.
- Apps use the mock keychain until release signing exists (see ARCHITECTURE.md).
- Cookies are flushed to disk every 5 seconds (Chromium alone waits about 30),
  so a crash or force quit loses at most the last few seconds of sign-ins.
- AAC works only as an audio track of its own in Media Source Extensions (mono
  or stereo, AAC-LC or HE-AAC). Not supported: plain `.m4a`/`.mp4` files, 5.1
  sound, encrypted audio, players that run Media Source Extensions in a worker,
  and anything with H.264 video.
- `Spikes/CEFSpike` is still in the tree (now using `scripts/embed-cef.sh`);
  it can be deleted when nobody needs its self-test.

## Requests filed

None.
