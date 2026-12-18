# Phase 8: Auto-archive and the archive

## What was built (Packages/Archive)

- **Per-space setting** "Archive Today tabs after": 12 hours, 24 hours (the default), 7 days, 30 days, or never.
  - Find it in Settings › Archive, one picker per space. With more than one space, an "All Spaces" picker above them sets every space at once; it shows "Mixed" while they differ.
  - Stored in `Space.archiveAfterHours`.
  - The default changed from 12 to 24 hours in BrowserCore (Phase 4 e0dfccf). Existing spaces keep their saved value.
  - A new or imported space takes over the limit the existing spaces share. If they differ, it gets the 24-hour default.
- **Scheduler** (`AutoArchiver`): runs at launch and every 10 minutes. It takes this over from TabManager's housekeeping (`archivesStaleTabsAutomatically = false`).
  - It archives Today tabs whose last use (`last_active_at`, else when created) is older than their space's limit.
  - Time on screen counts as use. TabManager updates `last_active_at` when a tab is opened, when it leaves the screen, every 10 minutes while it is visible (every pane of a split), and at quit.
  - The launch sweep can run before the selection is restored, so it also protects the tab remembered in the saved window state (and its split). If that state cannot be read, the sweep is skipped until the next run.
  - It never archives pinned tabs, favorites (they are not sidebar items), the active tab, or audible tabs.
  - Tabs using the camera or microphone are only protected while audible, until EngineKit reports capture (request filed).
  - The rules live in `ArchivePolicy` and are tested with an injected clock.
  - Debug interval: launch with `KEYSTONE_ARCHIVE_DEBUG_MINUTES=<minutes>` to archive after that many minutes in every space, checking every 30 seconds. It lasts for that run only. Older builds saved it as the setting `archive.debugMinutes`, which is now ignored and deleted at launch.
- **Archiving** closes the engine tab, removes the sidebar item and writes an archive row (`TabManager.archive(_:reason:)`, Phase 3 09b7ef0).
  - Reasons are `auto`, `closed` and `manual`.
  - Closing a Today tab and "Clear" in the sidebar both archive with `closed`, which stands in for the brief's "cleared". BrowserCore's reason enum has no separate case for it.
- **⇧⌘T** reopens the most recent closed tab from any space in its original space, switching there. Tabs archived for being idle are skipped, so a background archive can't take over undo-close (Phase 6 53b69a2).
- **Archived Tabs in the Library**: History › Show Archive, the command bar ("Show Archive"), or the sidebar's Library button, which opens the section used last (Archived Tabs first). It is a section of the sidebar's Library (`docs/phases/05-sidebar.md`); there is no archive window any more.
  - Search across titles and URLs.
  - Entries are grouped by day (Today, Yesterday, then dates) and then by space.
  - Click to restore into the top of that space's Today. Restoring shows the tab, switches space if needed and closes the Library.
  - Right-click to copy the link. The trash button, shown on hover, deletes an entry.
  - "Clear Entries Older Than 30 Days" is in the ellipsis menu.
  - Each row shows the site's icon, or a symbol for why it was archived. The tooltip gives the reason.
- **Command bar**: archived tabs show under "Archived" through the new results hook (`FeatureRegistry.commandBarProviders`). Choosing one restores it.

## How to test

```sh
cd Packages/Archive && swift test   # 9 tests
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
- Time on screen counting as use, the launch sweep keeping the remembered tab, the saved debug interval being dropped, the setter for all spaces, and new spaces taking over a shared limit.
- The archive list: grouping by day and space, search, purge of old entries, and delete.
- Registration: commands and the Library section they open, the settings pane, and the Archived provider, whose result restores the tab.

Manual acceptance in the real app, always with a scratch data folder so your own tabs are not archived:
1. Launch with a 1-minute interval: `KEYSTONE_DATA_DIR=/tmp/keystone-archive KEYSTONE_ARCHIVE_DEBUG_MINUTES=1 build/DerivedData/Build/Products/Debug/Keystone.app/Contents/MacOS/Keystone`
2. Open three tabs and pin one. Stay on another tab for about 2 minutes. The idle Today tab disappears, and the pinned one stays.
3. Open the Library (bottom-left): the tab is listed under Today. Click it and it comes back. ⇧⌘T after closing a tab reopens it.
4. Stay on one Today tab for 3 minutes, then switch to another. It is still there at the next sweep, and goes once it has been unused for over a minute.
5. Quit, wait over a minute and launch again with the same command. The last open tab is kept and selected; other overdue Today tabs are in the Library.
6. Add a second space. Settings › Archive then shows "All Spaces"; choosing 7 days there changes every row, and a space added afterwards also shows 7 days.

## Requests

`docs/requests/08-archive.md`: camera and microphone capture state.
