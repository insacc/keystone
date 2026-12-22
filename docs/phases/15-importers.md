# Phase 15: Import from Arc, Zen and Chrome

## What was built

**File → Import from Another Browser…** (also in Settings → Import, and in the
command bar under "import", "migrate", "arc" or "zen"):

1. **Pick a browser.** Keystone finds these on its own:
   - Arc (`~/Library/Application Support/Arc`);
   - every Zen profile;
   - every Chrome profile.

   **Choose Folder…** takes a copy of a profile from another Mac (a folder
   holding `StorableSidebar.json`, a Zen profile, or a Chrome profile).
2. **Preview.** Nothing is written yet. Each space is listed with a
   checkbox and its counts (pinned, folders, open). Below them are checkboxes
   for Favorites, open tabs (into Today) and history, and a picker that sends
   bookmarks into a space's Pinned section or skips them. Parts that could
   not be read show as warnings.
3. **Import.** A summary follows, e.g. "1 new space, 33 tabs, 9 folders,
   4 favorites, 4 bookmarks, 13902 history entries".

**Importing again works as a one-way sync:**
- spaces are matched by name, folders by title within their parent;
- pages already there (by URL) are skipped, and history merges
  idempotently;
- so re-running the import brings across only what is new.

It is manual, not automatic: you press Import again.

What comes across:

| | Arc | Zen | Chrome |
|---|---|---|---|
| Spaces (name, emoji, colour) | yes | yes | – |
| Pinned tabs and nested folders, in order | yes | yes | – |
| Open tabs into Today | yes | yes | – |
| Favorites | Favorites | Essentials | – |
| Bookmarks (into a space's Pinned, or skipped) | Chromium file, if any | `places.sqlite` | yes |
| History (up to 100,000 pages) | yes | yes | yes |
| Passwords | no: export them to your password manager (noted in the window) | no | no |

**Code** (`Packages/Importers`):

- **Readers** (pure, no AppKit):
  - `ArcSidebarReader` (with `ArcTree`), `ZenSessionReader` (with
    `PinnedTreeBuilder`), `ChromiumReader` and `FirefoxPlacesReader`;
  - `MozLZ4` decodes `.jsonlz4`;
  - `SQLiteSnapshot` reads another browser's database from a private copy,
    with its `-wal` file, because the browser may hold it open.
- `BrowserSources` finds and reads profiles; `ImportWriter` writes the
  choices; `ImportController` and `ImportView` are the window and the
  settings pane.
- The file layouts are in `docs/arc-import.md` and `docs/zen-import.md`.

Supporting commits:
- BrowserCore: `importHistory` merges many history entries in one transaction.
- Spaces: space colours are re-read before being saved, so colours another
  feature wrote (the import) are not overwritten by a stale copy.

## How it was checked

- `cd Packages/Importers && swift test`: tests on made-up profiles (plus an opt-in `readsRealProfiles`). They cover:
  - the Arc layout (nested folders, split view, easel skipped, renamed
    tabs, Favorites, emoji, colour);
  - the Zen layout (Essentials, nested folders, empty folder, glance skipped,
    pinned initial URL, colour), with `MozLZ4`;
  - Chrome bookmarks and history, and Firefox `places.sqlite`;
  - finding profiles under a fake home folder;
  - writing into a store, then importing again: nothing duplicates, and
    one new tab is added.
- **Real data on this Mac:**
  - `KEYSTONE_IMPORT_REAL=1 swift test --filter readsRealProfiles` reads the
    real Zen and Chrome profiles and writes them twice into a throwaway
    in-memory store. It prints counts only.
  - Zen: 1 space, 21 pinned tabs in 6 folders, 12 open tabs, 4 Essentials,
    4 bookmarks and 13,902 history pages, in about 1 s. Importing again added
    nothing.
  - Chrome: 280 history pages.

## What is left

- **Arc against a real file.** There is no Arc data on this Mac, so the Arc
  reader follows Arc's publicly known layout. The first import on the Mac
  that has Arc is the real test. If the preview looks wrong, follow
  "Checking a real file" in `docs/arc-import.md`.
- There is no first-launch prompt; the import starts from the File menu or
  Settings.
- Arc's per-space profiles and Zen's containers are not mapped to Keystone
  profiles: everything goes into the first profile, and history goes to
  every profile in use.

## Manual test

1. `make run` (with `KEYSTONE_DATA_DIR` pointing at a scratch folder to try it
   safely).
2. File → Import from Another Browser… → "Zen – Default (release)" → Read Zen.
3. Check the preview, then Import. The Zen space appears in the space switcher,
   with its pinned folders in order, the Essentials as Favorites, and history in
   the command bar.
4. Import again: the summary shows nothing new.
5. On the Mac with Arc: same steps, choosing Arc.
