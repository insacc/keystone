# Phase 4: BrowserCore

## What was built

BrowserCore is Keystone's data layer: SQLite through GRDB 7.12.1 (pinned),
no AppKit, no EngineKit. One migration (`v1-initial`) creates:

| Table | Columns |
|---|---|
| `profiles` | id, name, storage_dir |
| `spaces` | id, name, icon, theme (JSON), profile_id, sort_key, archive_after_hours |
| `sidebar_items` | id, space_id, parent_id, kind (tab/folder/split/note), section (pinned/today), title_override, pinned_url, current_url, title, favicon_url, sort_key, last_active_at, created_at, payload (JSON) |
| `favorites` | id, url, title, favicon_url, sort_key |
| `history` + `history_fts` (FTS5, kept in sync) | id, profile_id, url, title, visited_at, visit_count; unique (profile_id, url) |
| `archive` | id, space_id, url, title, favicon_url, archived_at, reason (auto/closed/manual) |
| `routing_rules` | id, sort_key, payload (JSON, owned by Routing) |
| `settings` | key, value (JSON, each module owns its keys) |
| `window_state` | one row, JSON `WindowState` (frame, sidebar width, active space, active item per space) |

Deleting a space deletes its sidebar and archive; deleting a folder deletes its contents.

First run seeds a "Default" profile (storage dir `Default`) and a "Home" space.

## Public API in brief

```swift
let store = try BrowserStore.open(at: url)       // or .inMemory(now:) for tests
// Profiles & spaces
profiles() createProfile(name:) renameProfile deleteProfile observeProfiles()
spaces() space(_:) createSpace(name:icon:profileID:placement:) updateSpace(_:_:)
renameSpace moveSpace(_:to:) deleteSpace (never the last one) observeSpaces()
// Sidebar
items(in:) contents(of:) -> SpaceContents (pinned/today trees) observeContents(of:)
createTab(in:url:title:section:parent:placement:)   // default: top of Today
createFolder insertItem(_:placement:) moveItem(_:to:section:parent:placement:)
pin unpin rename(_:to:) setPayload updateItem deleteItem
updateTab(_:url:title:faviconURL:) markActive(_:at:)  // batched; flush()
// Archive
archive(_:reason:) staleTabs(at:) archiveStaleTabs(at:keeping:)
archiveEntries(in:limit:) observeArchive restore(_:placement:) deleteArchiveEntry purgeArchive(olderThan:)
// Favorites, routing, settings, window
favorites() addFavorite updateFavorite moveFavorite removeFavorite observeFavorites()
routingRules() addRoutingRule updateRoutingRule moveRoutingRule deleteRoutingRule observeRoutingRules()
setting(_:as:) setSetting(_:to:) removeSetting rawSetting observeSetting
windowState() saveWindowState(_:)
// History
recordVisit(profile:url:title:at:) updateHistoryTitle recentHistory
searchHistory(profile:query:limit:) -> [HistoryMatch] deleteHistory clearHistory(profile:since:)
// Generic
observe { db in … }   // any read as an AsyncThrowingStream
```

- `BrowserStore` is `@MainActor`. Every read and write is `async` and runs on
  GRDB's queue (a `DatabasePool` for files, so reads never wait on writes).
- Observation: `observe…` streams yield the current value, then every
  committed change (GRDB `ValueObservation`).
- Ordering: `Placement` (`.top`, `.bottom`, `.before(id)`, `.after(id)`) over
  fractional-index `SortKey`s (`0-9A-Za-z`, never ending in `0`), so a
  drag-and-drop move rewrites one row (tested).
- Write-behind: `updateTab`/`markActive` merge into a per-item buffer that is
  written `flushInterval` (0.5 s) later, so every change hits disk within 1 s. A
  failed write keeps the buffer and retries. Call `flush()` at quit.
- History search: every word becomes an FTS5 prefix term. Results are ranked by
  bm25 (title weighted 4× over URL), plus a bonus when the host starts with the
  first word, log(visit count), and recency.
- Typed IDs (`SpaceID`, `SidebarItemID`, …) and `JSONText` for JSON columns.

## How to test

```sh
swift test --package-path Packages/BrowserCore      # 29 tests, in-memory and on-disk
swift test --package-path Packages/BrowserCore --enable-code-coverage   # ~96% line coverage
scripts/check.sh
```

## Notes

- `.swiftlint.yml`: `db` (GRDB's conventional `Database` parameter) joins the
  allowed short identifiers.
- Each package that depends on BrowserCore resolves GRDB from SwiftPM's shared
  cache. The first `swift test` on a new machine fetches it once.
- Not done yet: history retention/pruning policy, and migrating the sidebar
  between profiles (moving a space to another profile only changes `profile_id`).

## Requests filed

None.
