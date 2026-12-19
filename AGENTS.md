# Working on Keystone (rules for coding agents)

Keystone is a native macOS browser: Swift/AppKit UI, Chromium via CEF behind
EngineKit. Read `docs/ARCHITECTURE.md` before your first change. Several agents
work on this repo in parallel; these rules exist so their branches merge cleanly.

## One phase, one agent, one worktree

- You own exactly one phase from `ROADMAP.md`. Work in your own git worktree on
  your own branch, named after the phase slug:

  ```sh
  git worktree add ../keystone-05-sidebar -b phase/05-sidebar
  cd ../keystone-05-sidebar
  scripts/fetch-cef.sh      # Vendor/cef is gitignored; this reuses the download cache
  make project
  ```

- Never work on `main` directly. Never push or merge; hand back the branch.

## Stay in your module

- Edit only your own module (`Packages/<YourModule>/`), plus:
  - one line in `App/Sources/Features.swift` to install your feature (and its import), and
  - your own `docs/phases/<phase>.md` and your tick in `ROADMAP.md`.
- AppShell's registries are how you plug in. Call them from your feature's
  `register(in:)`; do not edit AppShell to wire yourself in.
- Feature modules never import other feature modules. If you need something
  from another feature, it belongs in a shared module: write a request.
- Do not edit `project.yml`, `scripts/`, `.swiftlint.yml` or another module's
  `Package.swift` unless your phase is about them.

## Public APIs of EngineKit and BrowserCore are frozen from feature branches

- Never change EngineKit's or BrowserCore's public API (or AppShell's
  registries) from a feature branch. If you need a new protocol, method, model
  field or registry, write a request in `docs/requests/<phase>.md`:
  what you need, why, the signature you propose, and what you did meanwhile.
- Work around the gap inside your module until the request lands (a local
  adapter, a stub, a disabled code path behind a clear `// REQUEST:` comment).
- Phases that own those modules (1-2 EngineKit, 3 AppShell, 4 BrowserCore)
  change them freely.

## Code rules

- Swift 6, strict concurrency, macOS 14+, Apple silicon. No warnings.
- UI is `@MainActor`. AppKit for windows, panels and performance-critical
  views; SwiftUI for self-contained views hosted in AppKit.
- Anything that floats over web content (command bar, Peek, find bar, menus,
  popovers) is a native child window or panel, never a subview over the page.
- Only EngineKit includes CEF headers. BrowserCore imports no AppKit, SwiftUI or EngineKit.
- Tests use Swift Testing (`import Testing`). Every module keeps its tests passing.
- Multi-line collection literals end with a trailing comma (SwiftLint enforces it).

## Releases

Deploying a new version follows `RELEASE.md`: bump the version, green check,
`make release`, which tags the source commit. Only release when the user asks.

## Before handing back

1. `scripts/check.sh` passes (it generates the project, builds the app, runs
   every package's tests, enforces dependency rules and SwiftLint). Do not hand
   back a red check, and do not weaken the check to make it green.
2. Write `docs/phases/<phase>.md`: what was built, what is left, how to test it
   (commands and manual steps), and any requests you filed.
3. Tick your phase in `ROADMAP.md` (`[x]` when done, `[~]` when partial, with a
   one-line note).
4. Commit on your branch with a message starting `Phase <N>: `.
