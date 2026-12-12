# Arc's sidebar file (StorableSidebar.json)

Arc keeps its sidebar in `~/Library/Application Support/Arc/StorableSidebar.json`.
Arc never documented the file. This description comes from Arc's
publicly known layout, the one open-source Arc exporters rely on. It has
**not yet been checked against a real file**: the importer (`ArcSidebarReader`) is
lenient on purpose, skipping what it doesn't recognise. When a real file is
available, check it against this page and fix what differs (see "Checking a
real file" below).

## Layout

```text
{
  "sidebar": {
    "containers": [
      { "global": {} },
      {
        "spaces": [ "<spaceID>", { space }, "<spaceID>", { space }, … ],
        "items":  [ "<itemID>",  { item  }, "<itemID>",  { item  }, … ],
        "topAppsContainerIDs": [ { "default": true }, "<favoritesContainerID>", … ]
      }
    ]
  }
}
```

- `spaces` and `items` are flat arrays that alternate an id string and its
  object. The reader keeps only the objects.
- **Space:**
  - `id` and `title`;
  - `containerIDs`, which alternate a key and an id:
    `["pinned", "<containerID>", "unpinned", "<containerID>"]`. The pinned
    container holds the space's pinned tabs and folders; the unpinned one holds
    its Today tabs;
  - `customInfo.iconType`: `{ "emoji_v2": "🚀" }` (or `emoji`) for an emoji
    icon. Arc's built-in symbol icons are skipped;
  - `customInfo.windowTheme`: a deeply nested colour description. The reader
    takes the first `{red, green, blue}` it finds (0...1) as the space colour.
- **Item:**
  - `id`, `parentID`, `childrenIds` (its children, in sidebar order), and
    `title` (set when the user renamed it);
  - `data` says what the item is:
    - `{ "tab": { "savedURL", "savedTitle" } }`: a tab. A renamed tab's
      `title` wins over `savedTitle`;
    - `{ "list": {} }`: a folder; its children are in `childrenIds`;
    - `{ "itemContainer": … }`: a container (pinned, unpinned or Favorites);
    - `{ "splitView": … }`: a split view; its tabs are imported as separate
      pinned tabs;
    - `{ "easel": … }` and anything else: skipped.
- **Favorites:** the `topAppsContainerIDs` array mixes markers (objects) and
  container ids (strings). Every container's tabs become Keystone Favorites,
  with duplicates removed.

## Mapping to Keystone

| Arc | Keystone |
|---|---|
| Space (title, emoji, colour) | Space (name, icon, `spaces.colors` setting) |
| Pinned container's tabs and folders, nested, in order | Pinned section |
| Unpinned container's tabs | Today (marked active now, so they get the normal auto-archive time) |
| Favorites (top apps) | Favorites |
| `User Data/Default/History` (Chromium) | History |
| `User Data/Default/Bookmarks` (Chromium, if any) | A "Arc Bookmarks" folder in a chosen space's Pinned section |

Only `http` and `https` pages are imported (`arc://` and others are skipped).

## Checking a real file

Never commit a real file: `fixtures/private/` is gitignored for copies.

1. Copy `StorableSidebar.json` to `fixtures/private/`.
2. In Keystone: File → Import from Another Browser… → Choose Folder…, and
   pick that folder. The preview shows each space with its pinned tabs,
   folders and open tabs, and the Favorites.
3. Compare against Arc. If something is missing, look at the file's shape
   (keys only, not values) and adjust `ArcSidebarReader`, this page, and the
   made-up fixture in `Packages/Importers/Tests/ImportersTests/Fixtures.swift`.
