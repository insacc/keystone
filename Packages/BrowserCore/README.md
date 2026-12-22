# BrowserCore

Keystone's data and state layer. It is a core module: it stores profiles, spaces, sidebar items, favorites,
history, the archive, routing rules, settings and window state in SQLite. It has no UI and knows nothing about
the browser engine.

## What it does

- Opens a SQLite database (or an in-memory one for tests) and runs numbered, append-only migrations.
- Seeds a "Default" profile and a "Home" space on first run.
- Manages profiles and spaces. The last space can never be deleted. Deleting a space deletes its sidebar and archive.
- Keeps each space's sidebar as trees of tabs, folders, splits and notes, in two sections: pinned and Today.
  New tabs go to the top of Today by default.
- Orders everything with fractional sort keys, so moving one item rewrites one row.
- Batches frequent tab updates (URL, title, favicon, last active time) and writes them within `flushInterval`
  (0.5 s by default). Call `flush()` before quitting.
- Archives tabs (reasons: auto, closed, manual), finds stale Today tabs, restores, deletes and purges entries.
- Records history per profile, with full-text search (SQLite FTS5) ranked by title and URL match, visit count
  and recency. It can also merge imported history.
- Stores favorites, routing rules (opaque JSON payloads owned by Routing), settings (any `Codable` value) and window state.
- Every `observe…` stream yields the current value, then every committed change.

## Main types

- `BrowserStore`: the entry point. `BrowserStore.open(at:)` or `BrowserStore.inMemory(now:)`. It is
  `@MainActor`; every read and write is `async` and runs on GRDB's queue.
- Models: `Profile`, `Space`, `SidebarItem` (with `Kind` and `Section`), `SpaceContents`, `Favorite`,
  `HistoryEntry`, `HistoryMatch`, `ArchiveEntry` (with `Reason`), `RoutingRule`, `WindowState`.
- `EntityID` and its typed aliases (`SpaceID`, `SidebarItemID`, `RoutingRuleID`, …): typed IDs.
- `JSONText`: a JSON column value that encodes and decodes any `Codable`.
- `Placement`: `.top`, `.bottom`, `.before(id)`, `.after(id)` for inserts and moves.
- `SortKey`: the fractional-index keys behind ordering.
- `BrowserCore.schemaVersion`: the number of migrations this build applies.
- `BrowserStoreError`: errors the store throws.

## Dependencies

- Depends on nothing else in Keystone.
- Must not import AppKit, SwiftUI or EngineKit. It builds and tests without a window server and without Chromium.
- Third party: [GRDB.swift](https://github.com/groue/GRDB.swift), pinned to 7.12.1.

## Tests

```sh
cd Packages/BrowserCore && swift test
```

The tests use in-memory and on-disk stores. They cover sort keys, migration and seeding, reopening a file,
spaces and profiles, the sidebar (creating, moving, folders, pinning, renaming, payloads), batched writes and
`flush()`, observation, the archive (including stale-tab auto-archive and purge), favorites, routing rules,
settings, window state, and history (visit counts, search ranking, clearing, imports).

## More

- [Phase 4: data model](../../docs/phases/04-data-model.md) (schema and API overview)
- [Architecture](../../docs/ARCHITECTURE.md)
