# Zen's profile files

Zen is a Firefox-based browser. Its profiles live in
`~/Library/Application Support/zen/Profiles/<random>.<name>/`. This layout was
checked against a real Zen profile (December 2026) by reading key names and
counts only.

## Spaces, Essentials and pinned tabs: `zen-sessions.jsonlz4`

Zen keeps its sidebar here, apart from Firefox's own session store.
`*.jsonlz4` is Mozilla's compressed JSON:
- the magic bytes `mozLz40\0`;
- the decompressed size, as a little-endian UInt32;
- one raw LZ4 block (`MozLZ4`, using Apple's `COMPRESSION_LZ4_RAW`).

Top-level keys: `tabs`, `folders`, `groups`, `spaces`, `splitViewData`, `lastCollected`.

- **`spaces`** (workspaces):
  - `uuid` and `name`;
  - `icon`, when set (an emoji or a `chrome://` icon; the second kind is skipped);
  - `theme.gradientColors`: the first colour found becomes the space colour.
- **`tabs`**, in sidebar order:
  - `zenWorkspace`: the space's `uuid`;
  - `pinned` and `zenEssential`. Essentials become Keystone Favorites;
  - `groupId`: the folder (or split-view group) the tab sits in;
  - `entries` and `index`, 1-based: the tab's back/forward list and its
    current page;
  - `_zenPinnedInitialState.entry`: the page the tab was pinned with. Pinned
    tabs import that, like Arc's "back to pinned URL";
  - `image`: the favicon URL, or the icon itself as a `data:image/` URL;
  - `zenIsGlance`: Glance (peek) tabs are skipped;
  - `zenIsEmpty`: the `about:blank` placeholders Zen keeps inside folders are
    skipped.
- **`folders`**:
  - `id`, `name` and `workspaceId`;
  - `parentId`, for nested folders;
  - `pinned`;
  - `emptyTabIds`;
  - `prevSiblingInfo`.

  A folder takes the place of the first tab found in it, or in a folder
  inside it. Folders with no tabs come last.
- **`groups`**: the same ids as `folders`, plus split-view groups
  (`splitView: true`). Tabs in a split-view group come across as plain tabs.

## Bookmarks and history: `places.sqlite`

The standard Firefox database. It is read from a private copy, together with
its `-wal` file, because Zen keeps it open.

- **Bookmarks:** `moz_bookmarks`, joined to `moz_places`, where `type` 1 is a
  bookmark and 2 a folder.
  - The toolbar (`toolbar_____`) comes in at the top level.
  - The menu, other and mobile roots become folders.
  - `place:` queries are skipped.
- **History:** from `moz_places`, the rows with `visit_count > 0`, newest
  first, up to 100,000. `last_visit_date` is in microseconds since 1970.

## Mapping to Keystone

| Zen | Keystone |
|---|---|
| Space (name, icon, colour) | Space |
| Pinned tabs and folders, nested, in order | Pinned section |
| Open (unpinned) tabs | Today |
| Essentials | Favorites |
| Bookmarks | A "Zen Bookmarks" folder in a chosen space's Pinned section |
| History | History |
