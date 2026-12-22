# Contributing to Keystone

Thanks for helping. Keystone is a native macOS browser in pre-alpha, so
expect things to move. Bug reports, fixes and small focused features are the
most useful contributions right now. For anything large, open an issue first
so we can agree on the approach before you spend time on it.

## Set up

Follow "Build from source" in the [README](README.md): Xcode 16+, Homebrew
tools, Rust, then `scripts/fetch-cef.sh`, `make project` and `make build`.

Run your build against a scratch profile:

```sh
KEYSTONE_DATA_DIR=/tmp/keystone-dev \
  build/DerivedData/Build/Products/Debug/Keystone.app/Contents/MacOS/Keystone
```

## Work on a branch

- Fork the repo and create a branch from `main`. A git worktree per branch
  works well, because `Vendor/cef` and the build folders are per checkout:

  ```sh
  git worktree add ../keystone-my-fix -b fix/my-fix
  cd ../keystone-my-fix
  scripts/fetch-cef.sh      # reuses the download cache
  make project
  ```

- Keep each pull request to one change. Refactors go separately from
  behaviour changes.

## Follow the module rules

Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) before your first change.
In short:

- Each module is a Swift package under `Packages/`, with its own README.
- Feature modules never import each other. Shared pieces belong in
  BrowserCore (data), AppShell (registries and hooks) or DesignSystem
  (components).
- Only EngineKit includes CEF headers. BrowserCore imports no AppKit,
  SwiftUI or EngineKit.
- Features plug into AppShell's registries from their `register(in:)`.
- Anything that floats over web content (menus, popovers, the command bar)
  is a native child window or panel, never a view on top of the page.

`scripts/check.sh` enforces the mechanical part of these rules.
[AGENTS.md](AGENTS.md) has the full rules that the project's coding agents
follow; they apply to people too.

## Code style

- Swift 6 with strict concurrency, macOS 14+, Apple silicon. No warnings.
- UI code is `@MainActor`. AppKit for windows, panels and
  performance-critical views; SwiftUI for self-contained views hosted in
  AppKit.
- Tests use Swift Testing (`import Testing`). Add or update tests with every
  change in behaviour.
- SwiftLint runs in strict mode (`.swiftlint.yml`). Multi-line collection
  literals end with a trailing comma.
- Comments say why, not what.

## Before you open a pull request

1. Run `scripts/check.sh` and make sure it ends with `check.sh: all green`.
   It generates the project, builds the app, runs a real-Chromium
   integration test and every package's tests, checks the dependency rules
   and runs SwiftLint. It takes a few minutes.
2. For a visible change, try it in the app and add a screenshot or a short
   recording to the pull request.
3. If you changed what a module does, update its README and its phase notes
   in `docs/phases/`.
4. Write the commit message as an imperative sentence that says what
   changes ("Keep media card controls visible in narrow sidebars"), with a
   body that says why when that is not obvious.

## Reporting bugs

Use the bug report form in GitHub issues. Include Keystone's version (from
Keystone → About Keystone), your macOS version, the steps to reproduce, and
what you expected. If Keystone crashed, attach the crash report from
Console.app → Crash Reports (look for `Keystone`). Check it for personal
information first.

Security problems go through [SECURITY.md](SECURITY.md), not public issues.

## Shipping your own build

Forks are welcome. Before you distribute a build of your own, change these
in `project.yml`, so your users do not get this project's updates or send
feedback to it:

- `PRODUCT_BUNDLE_IDENTIFIER` and `bundleIdPrefix` (`com.insacc.keystone`);
- `KEYSTONE_UPDATE_FEED` (the Sparkle appcast; leave it empty to turn
  updates off);
- `KEYSTONE_FEEDBACK_PROJECT` (where Report a Bug sends reports; empty opens
  a prefilled GitHub issue instead).

Also use a different name and icon: "Keystone" and its icon identify this
project.

## License

By contributing, you agree that your contributions are licensed under the
[Mozilla Public License 2.0](LICENSE), like the rest of Keystone.
