# Roadmap

One phase per agent, one branch per phase (`phase/<slug>`), notes in
`docs/phases/<slug>.md`. `[x]` done, `[~]` partially done (see its phase doc), `[ ]` not started.

| | Phase | Slug | Module(s) |
|---|---|---|---|
| [x] | 0 Repo | `00-repo` | everything (scaffold) |
| [x] | 1 Engine spike (GO: see docs/ENGINE_SPIKE.md) | `01-engine-spike` | Spikes/CEFSpike, project.yml |
| [x] | 2 EngineKit (protocols + FakeEngine, CEF bridge, EngineKitDemo, integration test in check.sh); H.264 probe inconclusive (native control -12906; renderer untested) | `02-enginekit` | EngineKit |
| [x] | 3 App shell and TabManager (window, TabManager, 5 registries, temp UI; Google sign-in left for manual check) | `03-app-shell` | AppShell, App |
| [x] | 4 Data model and persistence (GRDB, BrowserStore, FTS5 history, ~96% coverage) | `04-data-model` | BrowserCore |
| [x] | 5 Sidebar (outline with nested folders and drag and drop, favorites, Cmd-S hide and hover reveal; drag completion fixed, drag feel to confirm by hand; live folders (RSS/Atom, GitHub pull requests)) | `05-sidebar` | Sidebar |
| [x] | 6 Command bar and history (ranked grouped results, suggestions, History window, reopen/copy commands) | `06-command-bar` | CommandBar |
| [x] | 7 Spaces and profiles (switcher, sheets, Ctrl+1-9 / ⌥⌘arrows / swipe, Move to Space, isolated profiles + Profiles pane) | `07-spaces` | Spaces |
| [x] | 8 Auto-archive and archive (per-space interval, scheduler, archive window, ⇧⌘T across spaces, "Archived" in command bar) | `08-archive` | Archive |
| [x] | 9 Browser essentials and shortcuts (find, zoom, downloads, menus, permissions, full screen, Arc shortcuts; PDF export via print panel until request lands) | `09-essentials` | Essentials |
| [x] | 10 Split View | `10-split-view` | SplitView — 2–4 panes, drop zones, ⇧⌘D, persists; drag feel needs a manual pass |
| [x] | 11 Quick Window, Peek, default browser | `11-quick-window` | QuickWindow — Quick Window, Peek, link routing, default-browser button; check with real Slack/Mail links |
| [ ] | 12 Reserved (Boosts, deferred) | `12-boosts` | none yet |
| [x] | 13 Themes (per-space colour/gradient, intensity, light/dark, grain; AA-checked palette; cross-fade and swipe-follow; look needs a manual pass) | `13-themes` | Theming |
| [x] | 14 Ad blocking, extensions, site controls (adblock-rust + EasyList/EasyPrivacy, shield, site controls; Web Store extensions through `--load-extension`, sidebar actions and declared Manifest V3 popups) | `14-protection` | Protection |
| [~] | 15 Import from Arc, Zen and Chrome (built; Zen and Chrome checked on real data, Arc only on its public format) | `15-importers` | Importers |
| [x] | 16 Air Traffic Control (domain/contains/regex rules → space or Quick Window, ordered, tester, in-app opt-in, "Always open … in …") | `16-air-traffic-control` | Routing |
| [x] | 17 PiP, media, developer mode (auto PiP, sidebar media card + Now Playing/media keys, dev toolbar on local sites; next/prev awaits request; DRM pages get an "open in Safari" button, in-app playback needs a Widevine licence) | `17-media` | Media |
| [~] | 18 Notes and sync (18A Notes done: rich-text notes in the sidebar, searchable, pinnable; 18B Sync dropped for now) | `18-notes-sync` | Extras |
| [x] | 19 Funding and changelog (What’s New once per version, one-time Stripe tips in the app and on GitHub) | `19-funding` | Extras, README, GitHub |
| [x] | Claude DevTools (Settings › Remote Control opens the DevTools port on 127.0.0.1 for Claude Code's DevTools MCP server; off by default, URL bar badge, Claude extension hint; real Claude Code session untested) | `claude-devtools` | Protection, App |

Phases 1-4 are foundations: they own EngineKit, AppShell and BrowserCore and may
change those public APIs. Phases 5+ are features and must request API changes
through `docs/requests/<slug>.md`.
