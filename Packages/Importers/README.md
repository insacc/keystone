# Importers

Feature module that imports spaces, pinned tabs, folders, favorites, bookmarks
and history from Arc, Zen and Google Chrome.

## What it does

- **Finds browsers on this Mac.** Arc (`~/Library/Application Support/Arc`),
  every Zen profile and every Chrome profile. "Choose Folder…" also takes a
  copied profile folder, recognised by its files.
- **Previews before writing.** Reading happens off the main thread and
  changes nothing. The preview lists each space with a checkbox and its
  counts, plus checkboxes for favorites, open tabs and history, and a picker
  for where bookmarks go (a space's Pinned section, or skip). Parts that
  could not be read show as warnings.
- **Imports.** Spaces keep their name, emoji and colour. Pinned tabs and
  nested folders keep their order. Open tabs go to Today. Arc Favorites and
  Zen Essentials become Keystone Favorites. Bookmarks go into a
  "<Browser> Bookmarks" folder. History (up to 100,000 pages per profile)
  goes into every profile used by a space.
- **Importing again is a one-way sync.** Spaces are matched by name, folders
  by title, and pages already there (by URL) are skipped, so only what is new
  comes across. It runs only when you press Import.
- Passwords are not imported.

## Main types

- `ImportersFeature`: the `KeystoneFeature` (id `importers`). It registers:
  - the command `import.browser` ("Import from Another Browser…", File menu,
    no shortcut), which opens the import window;
  - the settings pane `import` ("Import").
- `BrowserSources`, `BrowserSource`: find profiles and read one into a
  `BrowserImport`.
- `BrowserImport`, `ImportedSpace`, `ImportedNode`, `ImportedLink`,
  `ImportedVisit`, `BrowserKind`: the data read, before anything is written.
- Readers (no AppKit):
  - `ArcSidebarReader` / `ArcTree`: Arc's `StorableSidebar.json`;
  - `ZenSessionReader` / `PinnedTreeBuilder`: Zen's `zen-sessions.jsonlz4`;
  - `ChromiumReader`: Chromium `Bookmarks` and `History` (Chrome and Arc);
  - `FirefoxPlacesReader`: Zen's `places.sqlite`;
  - `MozLZ4`: decodes Mozilla's `.jsonlz4`;
  - `SQLiteSnapshot`: reads another browser's database from a private copy,
    with its `-wal` file, since the browser may hold it open.
- `ImportWriter`, `ImportChoices`, `ImportSummary`: write the chosen parts into
  `BrowserStore` and report what changed. Space colours go into the
  `spaces.colors` setting.
- `ImportController`, `ImportView`: the window and the settings pane.

## Dependencies

- May import BrowserCore, EngineKit (public protocols only), AppShell and
  DesignSystem, plus Apple frameworks (SQLite3, Compression).
- Must not import any other feature module, or `EngineKitCEF`.
- The readers are plain Foundation code and only read other browsers' files.

## Tests

```sh
cd Packages/Importers && swift test
```

The tests run on made-up profiles. They cover `MozLZ4`, colour parsing, the
Arc and Zen layouts, Chromium bookmarks and history, Firefox `places.sqlite`,
finding profiles under a fake home folder, and writing into a store then
importing again without duplicates. An opt-in test reads this Mac's real
profiles and prints counts only:

```sh
KEYSTONE_IMPORT_REAL=1 swift test --filter readsRealProfiles
```

## More

- [Phase 15: Import from Arc, Zen and Chrome](../../docs/phases/15-importers.md)
- [Arc's sidebar file](../../docs/arc-import.md)
- [Zen's profile files](../../docs/zen-import.md)
- [Architecture](../../docs/ARCHITECTURE.md)
