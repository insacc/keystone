# Keystone

Keystone is a macOS browser inspired by Arc: a vertical sidebar of tabs,
spaces, a command bar, auto-archiving, Split View and Little Arc-style quick
windows. It is built the way Arc is built: a native Swift/AppKit app draws all
of the browser UI, and Chromium renders web pages through the Chromium
Embedded Framework (CEF).

Keystone is an independent project and is not affiliated with The Browser Company.

## Status

Pre-alpha. **Phase 0 (scaffold) is done**: the module structure, build scripts and
agent rules are in place, and the app opens a placeholder window. It does not
browse the web yet. See [ROADMAP.md](ROADMAP.md) for the phases.

## Requirements

- macOS 14 or later on Apple silicon
- Xcode 16 or later (Swift 6)
- Homebrew tools: `brew install xcodegen swiftlint cmake ninja`

## Build

```sh
git clone https://github.com/insacc/keystone.git
cd keystone
scripts/fetch-cef.sh    # downloads and verifies the pinned CEF build (~320 MB, cached)
make project            # generates Keystone.xcodeproj from project.yml
make run                # builds and launches Keystone
```

`scripts/check.sh` runs the full gate (dependency rules, build, all tests, lint).
Open `Keystone.xcodeproj` in Xcode for day-to-day work; never commit it, it is
regenerated from `project.yml`.

## Layout

```
App/            thin app target: entry point, Info.plist, entitlements, assets
Packages/       one Swift package per module (EngineKit, BrowserCore, AppShell,
                DesignSystem and the feature modules)
Vendor/cef/     CEF binary distribution (gitignored, fetched by script)
scripts/        fetch-cef.sh, check.sh
docs/           ARCHITECTURE.md, phases/, requests/
```

Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the layers and dependency
rules, and [AGENTS.md](AGENTS.md) before contributing.

## License

Not yet chosen. Until a license is added, all rights are reserved.
