# EngineKit

The bridge between Keystone and Chromium. It is a core module, and it is the only one that touches the
Chromium Embedded Framework (CEF). Everything else in Keystone talks to web pages through its Swift protocols.

## What it does

- Defines the browser engine as Swift protocols: engine, profiles, tabs, tab delegate, request filter.
- Runs real Chromium through CEF, with each tab as a native view the app puts on screen.
- Keeps profiles isolated: each has its own cookies, storage, cache and remembered permissions.
- Publishes each tab's state (URL, title, favicon, loading, history, audio, video, crash, zoom) as value
  snapshots and `AsyncStream`s.
- Page actions: navigation, find in page, zoom, JavaScript (promises awaited), CSS injection that persists
  across navigations, snapshots, DevTools, print, edit commands, mute, picture-in-picture, unload and restore.
- Hands every decision to the app through the delegate: new tabs, popups (real tabs that keep
  `window.opener`), navigation policy, context menus, permissions, downloads, HTTP auth, JavaScript dialogs,
  file choosers, fullscreen, crashes, console messages and media sessions.
- Calls a request filter for every network request (used for ad and tracker blocking).
- Plays AAC audio in Media Source Extensions (for example YouTube live streams), which stock CEF builds
  cannot decode. A script in each frame turns AAC buffers into FLAC ones, and `AACTranscoder` converts the
  data in the sandboxed renderer, using macOS's own AAC decoder.
- Ships `FakeEngine`, an in-memory engine for tests and UI work without Chromium.

## Main types

Product `EngineKit` (pure Swift, no CEF; what features and AppShell import):

- `Engine`, `EngineConfig`, `EngineError`: start and shut down the engine, make profiles, set the request filter.
- `EngineProfile`, `CookieStore`, `BrowsingDataTypes`: an isolated profile, its cookies, and data clearing.
- `PermissionStore`, `PermissionKind`, `PermissionDecision`: remembered permission decisions per origin, checked
  before the delegate is asked.
- `EngineTab`, `TabID`, `TabOptions`, `TabState`: one web page, its view and its state.
- `EngineTabDelegate`: everything a tab asks of, or reports to, the app. Every method has a default.
- `RequestFilter`, `FilterRequest`, `FilterDecision`, `ClosureRequestFilter`: per-request allow or block.
  `decide(_:)` runs on CEF's network thread, so it must be fast and thread-safe.
- `StateBroadcaster`: fans one value out to many `AsyncStream`s.
- `FakeEngine`, `FakeProfile`, `FakeTab`, `FakeCookieStore`: the in-memory engine. Fake views show the title
  and URL, and every event has a `simulate…` method.

Product `EngineKitCEF` (the real engine; only app targets link it):

- `CEFEngine.shared`: starts CEF and runs its message loop. `CEFEngine.bootstrapApplication()` installs the
  `NSApplication` subclass CEF needs; call it first in `main.swift`.
- `CEFProfile`, `CEFTab`, `CEFDownload`: Swift adapters over the bridge.
- `CEFBridge`: the Objective-C++ target that owns the CEF objects (`KSEngine`, `KSBrowserView` and friends).

Other targets:

- `AACTranscoder`: fragmented MP4 with AAC in, fragmented MP4 with FLAC out. Compiled into the CEF helper apps.
- `Helper/`: the helper app's `main` (sandbox on) and the AAC support script.
- `Demo/`: EngineKitDemo, a small app with one real tab that logs every engine event, and the integration test.

## Dependencies

- EngineKit depends on nothing else in Keystone.
- Third party: CEF, the pinned binary distribution in `cef.version`. `scripts/fetch-cef.sh` downloads it,
  checks it, unpacks it to `Vendor/cef/` and builds `libcef_dll_wrapper`. `Package.swift` finds it through
  `Vendor/cef/current`, relative to the repo root.
- Only EngineKit includes CEF headers. Features and AppShell import the `EngineKit` product only.
  `scripts/check.sh` fails if any other module imports `EngineKitCEF` or `CEFBridge`.
- All engine types are `@MainActor`; delegates are called on the main thread. The one exception is
  `RequestFilter.decide(_:)`.

## Tests

```sh
scripts/fetch-cef.sh   # once; Vendor/cef is gitignored
cd Packages/EngineKit && swift test
```

The unit tests check the engine contract against `FakeEngine` (navigation and history, state streams,
navigation policy, popups, permissions, downloads, unload and restore, close, JavaScript and CSS, find,
crashes, the request filter, cookies and data clearing) and the AAC to FLAC converter.

`scripts/check.sh` also runs the integration test (`scripts/engine-test.sh`, or `make engine-test`). It builds
EngineKitDemo and runs it with `--integration-test`, driving real Chromium against `Demo/Resources/fixture.html`.
It needs a GUI session; set `KEYSTONE_SKIP_ENGINE_TEST=1` to skip it. To try the engine by hand, run
`make demo` (or `make demo URL=https://example.org`).

Some behaviour can only be checked by hand: the right-click menu, camera and microphone prompts, HTTP auth,
the file upload panel, fullscreen video, DevTools and printing.

## Known limits

- Passkeys require Apple’s macOS browser entitlement in the running signature. Without it, `PublicKeyCredential` stays absent and public-key requests immediately reject with `NotAllowedError`. With it, the native sheet supports platform and phone passkeys on macOS 14+, and security keys on 14.4+. A cross-platform-only registration offers security keys, not phones. Only one visible tab can request a sheet at a time. The system controls dismissal; page timeouts are ignored. No conditional autofill, related origins, PRF, large blob or appid. See [release setup](../../RELEASE.md#passkeys).

- Chromium keeps zoom per host, so tabs on the same site share it.
- The media monitor and CSS injection cover the main frame, not cross-origin iframes.
- Site storage can only be cleared for origins open in a tab of the profile.
- AAC works only as its own audio track in Media Source Extensions (mono or stereo, AAC-LC or HE-AAC).

## More

- [Phase 1: engine spike](../../docs/phases/01-engine-spike.md)
- [Phase 2: EngineKit](../../docs/phases/02-enginekit.md)
- [Architecture](../../docs/ARCHITECTURE.md)
- Open requests for new EngineKit API: [08-archive](../../docs/requests/08-archive.md),
  [09-essentials](../../docs/requests/09-essentials.md), [17-media](../../docs/requests/17-media.md)
