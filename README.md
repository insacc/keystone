# Keystone

Keystone is a native macOS browser. All of its interface is Swift and AppKit:
a vertical sidebar of tabs, spaces, a command bar, Split View and small Quick
Windows. Web pages are rendered by Chromium, through the
[Chromium Embedded Framework](https://bitbucket.org/chromiumembedded/cef) (CEF).

Keystone is open source under the [Mozilla Public License 2.0](LICENSE).

[**☕ Buy Me a Coffee**](https://buy.stripe.com/fZu5kEaikeInaE22mM4AU00) · Support Keystone with a one-time tip of any amount.

![Keystone with its sidebar: Favorites, pinned tabs in a folder, and today's tabs](docs/images/sidebar.png)

## Looking for an Arc alternative?

If you liked the way [Arc](https://arc.net) works and want an open-source
browser built around the same ideas, Keystone is one. It keeps what Arc users
rely on most:

- tabs in a vertical sidebar, with Favorites, pinned tabs and folders;
- spaces, each with its own colour, tabs and optional profile;
- Today tabs that archive themselves when you stop using them;
- a command bar for everything (⌘T, ⌘L);
- Split View, Peek previews and a small window for links from other apps;
- Arc's keyboard shortcuts;
- a one-step [import from Arc](docs/arc-import.md) of your spaces, pinned
  tabs, Favorites and folders (also from Zen and Chrome).

Keystone is native Swift and AppKit on top of Chromium, so sites work as they
do in Chrome. It is a separate project, not made by or affiliated with The
Browser Company, and does not use any of Arc's code or artwork.

## Status

Pre-alpha. Keystone works as a daily browser, but expect rough edges,
missing features and changes to saved data between versions. [ROADMAP.md](ROADMAP.md) shows what is built.

## Features

- **Sidebar** of tabs, with pinned tabs, nested folders, drag and drop,
  Favorites, and a hide-and-reveal mode (⌘S).
- **Spaces**, each with its own tabs, theme and optional profile (separate
  cookies and logins). Switch with Ctrl+1–9, ⌥⌘arrows or a swipe.
- **Command bar** for addresses, search, open tabs, history and every
  command.
- **Auto-archive**: tabs you have not used in a while move to the archive,
  per space; ⇧⌘T reopens across spaces.
- **Split View** with 2–4 panes (⇧⌘D).
- **Quick Window** (⌥⌘N): links from other apps open in a small window you
  can move into a space or close.
- **Incognito windows** (⇧⌘N): history, cookies, site data and permissions stay
  in memory and are gone when the last one closes. Ad blocking stays on.
- **Peek**: links from pinned tabs and Favorites to other sites open in a
  preview card over the page.
- **Air Traffic Control**: rules that send links from other apps to a chosen
  space.
- **Protection**: ad and tracker blocking (adblock-rust with EasyList and
  EasyPrivacy) and per-site controls. Chrome Web Store extensions load,
  without toolbar buttons or popups.
- **Media**: automatic picture-in-picture, a media card in the sidebar,
  media keys and Now Playing.
- **Notes** in the sidebar, searchable and pinnable.
- **Import** from Arc, Zen and Chrome.
- **Remote control** for [Claude Code](docs/claude-code.md) through the
  Chrome DevTools protocol, off until you turn it on.
- Themes per space, a developer toolbar on local sites, and updates through
  Sparkle.

## Screenshots

| Command bar | Another space |
| --- | --- |
| ![The command bar over a page, listing open tabs to switch to](docs/images/command-bar.png) | ![The Work space, with its own pinned tabs and colour](docs/images/spaces.png) |
| **Light mode** | |
| ![The Work space in light mode](docs/images/light-mode.png) | |

The screenshots come from `scripts/ui-tour.sh`, which runs Keystone on a
scratch profile filled with made-up tabs.

## Download

Signed and notarized builds for Apple silicon Macs (macOS 14 or later) are on
the [releases page](https://github.com/insacc/keystone-releases/releases/latest).
Installed copies update themselves.

## Build from source

Requirements:

- macOS 14 or later on Apple silicon
- Xcode 16 or later (Swift 6)
- Homebrew tools: `brew install xcodegen swiftlint cmake ninja`
- Rust, for the ad-blocking library: `brew install rustup && rustup-init`

```sh
git clone https://github.com/insacc/keystone.git
cd keystone
scripts/fetch-cef.sh    # downloads and verifies the pinned CEF build (~320 MB, cached)
make project            # builds the Rust library and generates Keystone.xcodeproj
make build              # builds the Debug app
```

Run it against a scratch profile, so it does not touch your own data:

```sh
KEYSTONE_DATA_DIR=/tmp/keystone-dev \
  build/DerivedData/Build/Products/Debug/Keystone.app/Contents/MacOS/Keystone
```

`make run` opens the app with its normal profile in
`~/Library/Application Support/Keystone`.

Open `Keystone.xcodeproj` in Xcode for day-to-day work. Never commit it: it is
generated from `project.yml`.

`scripts/check.sh` is the full gate: dependency rules, the app build, a
real-Chromium integration test, every package's tests and SwiftLint. Run it
before sending a pull request.

## How it is built

A thin app target (`App/`) wires together Swift packages under `Packages/`.
Only EngineKit talks to CEF; everything else sees web pages through its
protocols. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains the layers
and the rules between them.

| Module | Role |
|---|---|
| [EngineKit](Packages/EngineKit/README.md) | The web engine: protocols, the CEF bridge, a fake engine for tests |
| [BrowserCore](Packages/BrowserCore/README.md) | Data model and storage (SQLite through GRDB) |
| [AppShell](Packages/AppShell/README.md) | Window, tab manager and the registries features plug into |
| [DesignSystem](Packages/DesignSystem/README.md) | Shared colours, components and icons |
| [Sidebar](Packages/Sidebar/README.md) | The tab sidebar |
| [CommandBar](Packages/CommandBar/README.md) | Command bar and history |
| [Spaces](Packages/Spaces/README.md) | Spaces and profiles |
| [Archive](Packages/Archive/README.md) | Auto-archive and the archive window |
| [Essentials](Packages/Essentials/README.md) | Find, zoom, downloads, menus, permissions, shortcuts |
| [SplitView](Packages/SplitView/README.md) | Split View |
| [QuickWindow](Packages/QuickWindow/README.md) | Quick Window, Peek and the default-browser setting |
| [Theming](Packages/Theming/README.md) | Per-space themes |
| [Protection](Packages/Protection/README.md) | Ad blocking, extensions, site controls |
| [Importers](Packages/Importers/README.md) | Import from Arc, Zen and Chrome |
| [Routing](Packages/Routing/README.md) | Air Traffic Control |
| [Media](Packages/Media/README.md) | Picture-in-picture, media controls and the developer toolbar |
| [Extras](Packages/Extras/README.md) | Notes, and Report a Bug / Send Feedback |

Other folders:

```
App/        app target: entry point, Info.plist, entitlements, assets
Packages/   one Swift package per module (above)
Spikes/     the engine spike that chose CEF (not shipped)
Vendor/cef/ CEF binary distribution (gitignored, fetched by scripts/fetch-cef.sh)
scripts/    fetch-cef, check, package and release scripts
docs/       architecture, per-phase notes (docs/phases), API requests (docs/requests)
```

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems privately,
as [SECURITY.md](SECURITY.md) describes. Everyone taking part follows the
[code of conduct](CODE_OF_CONDUCT.md). Maintainers publish releases with
[RELEASE.md](RELEASE.md).

## License

Keystone is licensed under the [Mozilla Public License 2.0](LICENSE). It uses
CEF and Chromium, Sparkle, GRDB.swift and adblock-rust; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Keystone is an independent project and is not affiliated with The Browser
Company, Google or the Chromium project.
