# Engine spike: CEF inside a native Swift macOS app

Phase 1. Throwaway app in `Spikes/CEFSpike`, built from `project.yml` (target
`CEFSpike` plus five helper targets). CEF `158.0.7+g8900448`, Chromium
`158.0.8127.108`, standard (non-proprietary-codec) binary distribution, macOS 26.3,
Apple silicon, Xcode 26.6.

```sh
make spike            # build and open the spike window
make spike-selftest   # automated probes, prints SPIKE: result lines (~2.5 min)
Spikes/CEFSpike/run-selftest.sh --tabs-only   # just the 20-tab memory step
```

In the window: the segmented control (or ⌘1 / ⌘2) switches between browser A
(request context `ProfileA`, Google) and browser B (`ProfileB`, Wikipedia). The URL
field navigates the visible one. Buttons open DevTools, a Chrome-style top-level
window (Chrome Web Store), an Alloy top-level window (YouTube), and 20 extra tabs.

## Recommendation: GO, with two product decisions to make now

CEF works as Keystone's engine for the core of the product: native AppKit UI,
many browsers hosted as child `NSView`s in one window, instant switching without
reloads, live resize, isolated profiles, DevTools, downloads, permissions, a
working popup blocker. Nothing found blocks Phases 2-11.

Two capabilities do **not** come with the stock CEF build and must be decided:

1. **Extensions in embedded tabs: partly, through `--load-extension`.** *(Corrected
   2026-12-15. The spike said no without trying it; see "Extensions, tested" below.)*
   On macOS CEF forces the Alloy runtime style for any browser that has a parent
   `NSView`, and CEF 158 has no extension API of its own. But Chromium's
   `--load-extension` switch loads unpacked extensions into every profile, and they
   run in our tabs. Extension UI (toolbar buttons, popups) does not exist there.
2. **No H.264/AAC and no Widevine.** Standard CEF builds ship only open codecs.
   Ordinary YouTube uploads work (VP9/AV1/Opus), but plain MP4 video, many
   social and news sites, and every DRM service (Netflix, Spotify Web,
   Disney+, Prime Video) do not. *(Updated 2026-12-16: YouTube live streams with
   AAC-only audio now play; macOS decodes the AAC. See docs/phases/02-enginekit.md.)*
   Recommendation: build CEF from source with proprietary codecs before any public
   release (Phase 17 or earlier); for DRM, offer "Open in Safari/Chrome" until a
   Widevine licence is obtained (see options below).
   *(Decided 2026-12-23: Keystone keeps CEF's official Standard build and does not
   build CEF with proprietary codecs. macOS decodes AAC; H.264 video and DRM stay
   unsupported. This keeps codec patent licensing out of the project.)*

## Results

| Capability | Result | Notes |
|---|---|---|
| CEF init in a Swift app (NSApplication subclass with `CefAppProtocol`, ObjC++ bridge, 5 helpers, ad-hoc signing) | **works** | `SpikeApplication` is the principal class; Swift calls a small ObjC header (`CEFBridge.h`). |
| Two browsers as child `NSView`s in one window | **works** | Both load (Google, Wikipedia). |
| Switch without reloading | **works** | Load count unchanged across 4 switches; a JS heap marker set before switching is still there after. Hidden browser gets `WasHidden(true)`. |
| Live resize | **works** | Engine view frame equals container frame at 900×600 and 1500×950. Visual smoothness during drag not measured by the automated run: check by hand. |
| Separate profiles (two `CefRequestContext`s, separate cache paths) | **works** | Cookie + localStorage set in A on an origin are invisible to B on the same origin. Two Google accounts: not done automatically (needs a human sign-in), but this is the same mechanism. |
| Runtime style: Alloy, embedded | **works** | Forced: requesting Chrome style for a child view logs `Chrome style is not supported for this browser` and yields Alloy. |
| Runtime style: Chrome, top-level CEF window | **works** | Opens a CEF-owned window with Chrome UI; cannot be embedded in our window. |
| Chrome Web Store extensions (1Password, uBlock Origin Lite, Dark Reader) | **partial** (embedded, via `--load-extension`) | uBlock Origin Lite and Dark Reader work in our tabs. No toolbar buttons or popups, so 1Password is not fully usable. See "Extensions, tested". |
| Picture-in-picture | **partial** | `pictureInPictureEnabled` and Document PiP APIs are present. Actually entering PiP needs a user gesture; synthetic clicks did not reach the page from a background-launched app. **Manual:** play a YouTube video, right-click twice, Picture in Picture. |
| Media keys / Now Playing | **manual** | `navigator.mediaSession` exists. Check play/pause keys and Control Center while a YouTube tab plays. |
| DevTools | **works** | `ShowDevTools` opens a CEF-owned window. Docked DevTools would need our own view. |
| Downloads | **works** (with handler) | Alloy cancels downloads unless `OnBeforeDownload` continues them. Spike saves to `~/Downloads/CEFSpike/`. |
| `window.open` without a gesture | **blocked** | Popup blocker active, as in Chrome. |
| `window.open` with a gesture, Google OAuth popups | **manual** | Default CEF popup windows are allowed in `OnBeforePopup` and keep `window.opener`. Click any "Sign in with Google" button to check. |
| File upload | **manual** | Alloy uses CEF's default `NSOpenPanel`. |
| Camera / microphone | **partial** | `getUserMedia` present; permission callbacks implemented (spike grants all and logs). Info.plist has usage strings. **Manual:** https://webcamtests.com or a Meet test call. |
| VP9, AV1, Opus, MP3, MSE (VP9) | **works** | `canPlayType` "probably"; ordinary YouTube uploads play. Live streams with AAC-only audio play through EngineKit's AAC support, not in plain CEF. |
| H.264, AAC, HEVC | **no** | `canPlayType` "" and an H.264 MP4 does not play. Needs a proprietary-codec build. |
| Widevine DRM (Netflix, Spotify Web) | **no** | `requestMediaKeySystemAccess('com.widevine.alpha')` → `NotSupportedError`. |
| Memory, 20 tabs + 2 | **measured** | Baseline (2 tabs + Chrome window + DevTools) 11 processes, ~1.4 GB. With 20 more tabs: 59-82 processes (53-76 renderers), summed RSS 7.7-9.0 GB across runs. Summed RSS overcounts shared pages; the shape matters more: site isolation gives every cross-site iframe its own renderer. |
| Quit with many browsers | **works** (after fixes) | See gotchas 4 and 5. |

### Extensions, tested (2026-12-15)

Keystone's Debug build, CEF 158.0.7, macOS 27, started with
`--load-extension=<folder>`. The probe was a Manifest V3 extension whose content
script messages its service worker, which replies with `sender.tab.id`; the content
script then puts that number in the page title. **Pass:**

| Check | Result |
|---|---|
| Embedded tab, default profile | title `KS-EXT-503675492` |
| Embedded tab, space with a second profile | title `KS-EXT-503675544`; each profile runs its own service worker |
| Dark Reader 4.9.135 from the Web Store | darkens a white page in both profiles |
| uBlock Origin Lite 2026.1214.1444 from the Web Store, Keystone's blocker off | blocks ad requests on a test page and theverge.com; the same requests load with it off |

Limits:

- `chrome.tabs.query({})` returns an empty list, although `sender.tab` is set.
  Extensions that look for open tabs (to message or update them) won't find any.
- No toolbar buttons or popups.
- The switch is read once at startup, so changes need a relaunch.
- The switch separates folders with commas and has no escape for one in a path.

## Choices

**Runtime style: Alloy** for every tab. It is the only style that can live inside
our window, and it gives the client the callbacks a browser shell needs
(downloads, permissions, popups, dialogs). Chrome style stays available for
special CEF-owned windows if we ever want one.

**Message loop: `CefRunMessageLoop()`**, called from Swift after `CefInitialize`.
On macOS it runs `-[NSApp run]` itself, so AppKit's own event loop drives
everything: event-tracking run-loop modes (live resize, scroll elasticity, menu
tracking), Core Animation and trackpad gestures behave exactly as in any AppKit
app, with no timer-driven pumping. The alternative, `external_message_pump` with
`CefDoMessageLoopWork()` scheduled from `OnScheduleMessagePumpWork`, is for hosts
that own the run loop (e.g. a SwiftUI `@main App`) and adds scheduling latency and
complexity. Consequences: Keystone keeps a `main.swift` entry point (no SwiftUI
`App` lifecycle), `NSApplication.terminate` is overridden to close browsers and
call `CefQuitMessageLoop()`, and `CefShutdown()` runs after the loop returns.
(`multi_threaded_message_loop` is not supported on macOS.)

## Process and bundle layout

```
CEFSpike.app/Contents/
  MacOS/CEFSpike                         browser process (Swift + ObjC++ bridge)
  Frameworks/
    Chromium Embedded Framework.framework/   re-laid out as a versioned framework:
      Versions/A/{Chromium Embedded Framework, Libraries/, Resources/}
      Versions/Current -> A; top-level symlinks
    CEFSpike Helper.app                  utility processes
    CEFSpike Helper (GPU).app
    CEFSpike Helper (Renderer).app
    CEFSpike Helper (Plugin).app
    CEFSpike Helper (Alerts).app
```

- All five helpers are the same `process_helper_mac.mm` (load framework with
  `CefScopedLibraryLoader::LoadInHelper`, then `CefExecuteProcess`), built from one
  XcodeGen target template with different `PRODUCT_NAME`s and bundle IDs
  (`…cefspike.helper`, `.gpu`, `.renderer`, `.plugin`, `.alerts`). Names must be
  exactly `<App> Helper (<Role>).app`: CEF finds them by name.
- Main and helpers link only `libcef_dll_wrapper.a`; the framework is loaded at
  runtime (`LoadInMain` / `LoadInHelper`), not linked.
- Build flags must match the wrapper: C++20, no RTTI, no exceptions.
- `Spikes/CEFSpike/embed-cef.sh` (post-build) copies framework and helpers.

## Signing (ad-hoc, local)

1. Xcode signing is **off** for the app target (`CODE_SIGNING_ALLOWED = NO`); helpers
   are signed normally by Xcode.
2. `embed-cef.sh` signs inside-out: framework, each helper, then the app
   (`codesign --force --sign -`). `codesign --verify --deep --strict` passes.
3. Hardened runtime is off in the spike. For Developer ID + notarization later:
   hardened runtime on, helpers need `com.apple.security.cs.allow-jit` (renderer,
   GPU), `allow-unsigned-executable-memory` and `disable-library-validation` as CEF
   documents per helper; sign with a real identity, `--options runtime`, then notarize.
4. Sandbox: the spike sets `no_sandbox = true`. The product should link
   `cef_sandbox.a` into the helpers and use `CefScopedSandboxContext` (Phase 2).

## Gotchas hit

1. **Chrome style cannot be embedded.** A parent `NSView` forces Alloy on macOS
   (`cef_types_mac.h`: "Alloy style will always be used if parent_view is provided").
2. **Xcode rejects CEF's flat framework** during product validation ("did not contain
   an Info.plist"), even with signing off and `VALIDATE_PRODUCT = NO`, and an
   aggregate target doesn't help because the stale copy is validated on the next
   incremental build. Fix: embed it in the standard versioned layout.
3. **Xcode's signer** also trips on the flat framework; sign in the script instead.
4. **Closing a tab never finishes by default.** With `DoClose` returning false CEF
   sends `performClose:` to the hosting *window* and `OnBeforeClose` waits for it.
   For tabs, `DoClose` must remove CEF's `NSView` from its superview and return
   true; then `OnBeforeClose` fires. Before this fix quitting hung with 22 browsers
   open.
5. **Browsers still being created when quit starts** never get closed. Close any
   browser in `OnAfterCreated` if quitting has begun.
6. **Keychain prompt:** Chromium asks for "Chromium Safe Storage" on first cookie
   write. The spike passes `--use-mock-keychain`; Keystone must use the real
   keychain with its own service name and a clear first-run moment.
7. `CefScopedLibraryLoader` must live until after `CefShutdown()` (kept in a static).
8. `NSApp` must not be touched before `[SpikeApplication sharedApplication]`, or
   CEF's `CefAppProtocol` checks fail.
9. **AppKit text-field trap** (our bug, but every browser shell will hit it): an
   `NSTextField` fires its action on end-editing, so moving focus to the web view
   "re-submits" the URL and reloads. Set `sendsActionOnEndEditing = false`.
10. `CefBrowserHost::SendMouseClickEvent` does nothing for windowed (non-OSR)
    browsers; synthetic `NSEvent`s via `NSWindow.sendEvent` didn't reach the page
    either when the app wasn't frontmost. UI automation needs real events (XCUITest
    or Accessibility-permitted CGEvents).
11. One `SIGSEGV` inside the CEF framework (main thread, null+8) happened in the
    first full run, during the 20-tab step with popups and a Chrome-style window
    open, before fixes 4-5. It did not reproduce in five later full or 20-tab runs.
    The framework is stripped; for real crashes download the matching
    `*_release_symbols.tar.bz2` from the CEF builds index to symbolicate.
12. Site isolation means many renderer processes (above). We'll need tab
    discarding for background and archived tabs, and possibly
    `--renderer-process-limit` on low-memory Macs.

## Options for the gaps

| Gap | Option | Rough effort |
|---|---|---|
| H.264 / AAC / HEVC | Build CEF from source with `proprietary_codecs=true ffmpeg_branding=Chrome` (VideoToolbox decode) | 1-2 days to set up; each build ~4-6 h on an M-series Mac, ~150 GB disk; then a CI job per CEF bump. `scripts/codecs.sh` drives this build and `KEYSTONE_CEF_ARCHIVE` in `scripts/fetch-cef.sh` installs it; neither has been run end to end yet. Patent licensing for distributing H.264/AAC decoders needs a check. |
| Widevine (Netflix, Spotify, Disney+) | Apply for a Widevine licence from Google, build CEF with `enable_widevine=true`, VMP-sign releases | Weeks to months of paperwork; Google may decline small or open-source projects. |
| Widevine, short term | "Open in Safari/Chrome" for DRM sites (detect `requestMediaKeySystemAccess` failure or a site list) | ~1 day in Phase 17. |
| Extensions | Built-in content blocker in EngineKit: EasyList/uBlock filter lists compiled to a matcher, applied in `CefResourceRequestHandler` | Phase 14 as planned, ~1-2 weeks for a solid blocker. |
| Extensions (toolbar buttons, popups, full `chrome.tabs`) | Custom Chromium build (as Arc did) instead of CEF | Months; out of scope. |
| Password managers without extensions | macOS Passwords/iCloud Keychain AutoFill is not available to Chromium views; Chromium's own password manager in Alloy is limited. Native integration with 1Password's app needs research. | Research task in Phase 14. |

## Manual checklist (for the human)

Run `make spike`, then:

- [ ] Window shows two pages; ⌘1 / ⌘2 switch instantly; drag-resize is smooth.
- [ ] Sign into Google in A and a different account in B; both stay signed in after switching.
- [ ] YouTube (Alloy window button): video plays; Picture in Picture from the context menu.
- [ ] Media keys pause/play the YouTube tab; Control Center shows Now Playing.
- [ ] "Sign in with Google" on a third-party site opens a popup and completes.
- [ ] File upload on any upload form opens the macOS open panel.
- [ ] Camera/mic test page: permission prompt from macOS, video shows.
- [ ] Netflix / Spotify Web: expected to fail (no Widevine); note the message.
- [ ] Chrome-style window: try installing uBlock Origin Lite from the Web Store.
