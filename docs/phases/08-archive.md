# Phase 8: Auto-archive and the archive

## What was built (Packages/Archive)

- **Per-space setting** "Archive Today tabs after": 12 hours, 24 hours (the default), 7 days, 30 days, or never.
  - Find it in Settings › Archive, one picker per space.
  - Stored in `Space.archiveAfterHours`.
  - The default changed from 12 to 24 hours in BrowserCore (Phase 4 e0dfccf). Existing spaces keep their saved value.
- **Scheduler** (`AutoArchiver`): runs at launch and every 10 minutes. It takes this over from TabManager's housekeeping (`archivesStaleTabsAutomatically = false`).
  - It archives Today tabs whose last use (`last_active_at`, else when created) is older than their space's limit.
  - It never archives pinned tabs, favorites (they are not sidebar items), the active tab, or audible tabs.
  - Tabs using the camera or microphone are only protected while audible, until EngineKit reports capture (request filed).
  - The rules live in `ArchivePolicy` and are tested with an injected clock.
  - Hidden debug setting `archive.debugMinutes` (an Int setting): archive after that many minutes instead, checking every 30 seconds.
- **Archiving** closes the engine tab, removes the sidebar item and writes an archive row (`TabManager.archive(_:reason:)`, Phase 3 09b7ef0).
  - Reasons are `auto`, `closed` and `manual`.
  - Closing a Today tab and "Clear" in the sidebar both archive with `closed`, which stands in for the brief's "cleared". BrowserCore's reason enum has no separate case for it.
- **⇧⌘T** reopens the most recent closed tab from any space in its original space, switching there. Tabs archived for being idle are skipped, so a background archive can't take over undo-close (Phase 6 53b69a2).
- **Archive window**: History › Show Archive, the command bar ("Show Archive"), or the sidebar's Library button.
  - Search across titles and URLs.
  - Entries are grouped by day (Today, Yesterday, then dates) and then by space.
  - Click to restore into the top of that space's Today. Restoring shows the tab and switches space if needed.
  - Right-click to copy the link. The trash button deletes an entry.
  - "Clear Entries Older Than 30 Days".
- **Command bar**: archived tabs show under "Archived" through the new results hook (`FeatureRegistry.commandBarProviders`). Choosing one restores it.

## How to test

```sh
cd Packages/Archive && swift test   # 4 tests
scripts/check.sh
```

The tests cover:
- The policy table: pinned tabs, folders, "never", protected tabs and the idle limit.
- The acceptance flow with a 1-minute debug interval.
  - Nothing is archived before a minute has passed.
  - After that, the idle Today tab goes to the archive.
  - The pinned, audible and active tabs stay.
  - Restoring brings the tab back to the top of Today.
  - The 24-hour default and "never" are respected.
- The archive window: day grouping, search, purge of old entries, and delete.
- Registration: commands, the settings pane, and the Archived provider, whose result restores the tab.

Manual acceptance in the real app:
1. Set the hidden interval: `sqlite3 ~/Library/Application\ Support/Keystone/Keystone.sqlite "insert or replace into settings(key, value) values('archive.debugMinutes', '1')"`
2. Relaunch, open three tabs and pin one. Stay on another tab for about 1.5 minutes. The idle Today tab disappears, and the pinned one stays.
3. Open the Library (bottom-left): the tab is listed under Today. Click it and it comes back. ⇧⌘T after closing a tab reopens it.
4. Remove the setting afterwards: `delete from settings where key='archive.debugMinutes'`.

## Requests

`docs/requests/08-archive.md`: camera and microphone capture state.
