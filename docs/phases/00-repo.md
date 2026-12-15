# Phase 0: Repo

## What was built

- Repo layout: `App/` (thin app target), `Packages/` (17 local Swift packages,
  each with a Swift Testing target), `scripts/`, `docs/`, `Vendor/cef/` (gitignored).
- `project.yml` (XcodeGen). `Keystone.xcodeproj` is generated and gitignored.
  Ad-hoc signing (`CODE_SIGN_IDENTITY = -`) so anyone can build without an Apple team.
- `cef.version` pins CEF `158.0.7+g8900448+chromium-158.0.8127.108`
  (Chromium 158.0.8127.108, newest stable `macosarm64` build on 2026-12-11).
- `scripts/fetch-cef.sh`: index lookup, SHA1 check, cached download, extraction,
  `libcef_dll_wrapper` build with CMake (Ninja if present). `--force` rebuilds.
- `scripts/check.sh`: CEF present, dependency rules, project generation, app
  build, all package tests, SwiftLint `--strict`.
- AppShell: `KeystoneFeature` / `FeatureRegistry`, and `MainWindowController`
  with the placeholder layout (hidden title bar, full-size content view, traffic
  lights over a 240 pt vibrant sidebar, empty content area).
- Every feature module has a `<Name>Feature` installed by `App/Sources/Features.swift`.
- Docs: `ARCHITECTURE.md`, `AGENTS.md`, `CLAUDE.md`, `README.md`, `ROADMAP.md`,
  `docs/requests/README.md`.

## Decisions worth knowing

- Feature registration lives in the app target (`App/Sources/Features.swift`),
  not in AppShell: features depend on AppShell, so AppShell importing them would
  be a package cycle.
- Each feature package depends on all four shared modules up front, so feature
  agents never need to touch their `Package.swift` to get started.
- Trailing commas are mandatory in multi-line literals (one-line diffs).

## What's left

- No LICENSE yet (repo is private for now; license to be chosen before it goes public).
- CEF is fetched and the wrapper is built, but nothing links it yet: Phase 1.
- App icon is an empty asset slot.
- Release signing and notarization.

## How to test

```sh
scripts/fetch-cef.sh          # first time only; ~320 MB download, cached afterwards
make project && scripts/check.sh
make run                      # placeholder window opens
```

Expected window: no title text, traffic lights at the top left over a
translucent 240 pt sidebar, an empty opaque content area to its right. The
AppShell tests assert the style mask, the sidebar frame, the traffic lights
falling inside the sidebar, and that the window does not collapse.
