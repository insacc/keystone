# Phase 1: Engine spike

## What was built

- `Spikes/CEFSpike`: a throwaway AppKit app (Swift UI code, Objective-C++ CEF
  bridge behind `CEFBridge.h`, five helper apps) that hosts two CEF browsers as
  child `NSView`s with separate request contexts.
- `project.yml`: `CEFSpike` app target, `CEFSpikeHelper*` targets from one
  template, post-build `embed-cef.sh` (versioned framework layout, inside-out
  ad-hoc signing).
- `--selftest` mode plus `run-selftest.sh`: automated probes for runtime style,
  resize, switching, profile isolation, codecs/DRM/PiP APIs, popups, DevTools,
  downloads, Chrome-style windows and 20-tab memory.
- `make spike`, `make spike-selftest`.
- `docs/ENGINE_SPIKE.md`: results, choices, layout, signing, gotchas, options, go/no-go.

## Outcome

GO on CEF, Alloy style for all tabs, `CefRunMessageLoop` driving `NSApp`. Two
product decisions are flagged in ENGINE_SPIKE.md: no Web Store extensions in
embedded tabs (plan built-in blocking), and no H.264/AAC/Widevine in stock CEF
builds (plan a proprietary-codec CEF build; DRM fallback to another browser).

## What's left

- Manual checks listed at the end of ENGINE_SPIKE.md (Google logins, PiP, media
  keys, OAuth popup, file upload, camera/mic, Web Store install in a Chrome-style window).
- The spike is not part of `scripts/check.sh` and is not linted; Phase 2 rebuilds
  the bridge properly inside EngineKit and the spike can then be deleted.

## How to test

```sh
scripts/fetch-cef.sh
make spike             # window with two browsers; ⌘1/⌘2 switch
make spike-selftest    # prints SPIKE:result lines, exits 0
```
