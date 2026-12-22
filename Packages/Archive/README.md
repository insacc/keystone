# Archive

Auto-archive of idle Today tabs, and the Archived Tabs section of the Library where you find them again.
It is a feature module.

## What it does

- Per-space setting "Archive Today tabs after": 12 hours, 24 hours (the default), 7 days, 30 days or never.
  Stored in `Space.archiveAfterHours`. With more than one space, an "All Spaces" picker sets every space at
  once and shows "Mixed" while they differ.
- Archives idle Today tabs at launch and every 10 minutes. A tab's last use is its last active time, or when it
  was created. It takes this job over from TabManager's housekeeping.
- Never archives pinned tabs, the active tab or audible tabs. A split is archived as a whole, and stays while
  any of its panes is protected. The launch sweep also keeps the tab remembered in the saved window state.
- Tabs using the camera or microphone are only protected while audible, until EngineKit reports capture
  (see the request below).
- Archived Tabs in the Library: search titles and URLs, entries grouped by day (Today, Yesterday, then dates)
  and then by space. Click to restore a tab to the top of its space's Today. Right-click to copy the link.
  The trash button deletes an entry. The ellipsis menu has "Clear Entries Older Than 30 Days".
- Archived tabs show in the command bar under "Archived"; choosing one restores it.
- Debug: launch with `KEYSTONE_ARCHIVE_DEBUG_MINUTES=<minutes>` to archive after that many minutes in every
  space, checking every 30 seconds, for that run only.

## Main types

- `ArchiveFeature` (`id = "archive"`): the `KeystoneFeature`. It registers:
  - the Library section "Archived Tabs" (`id "archive"`, order 40);
  - the command `archive.show`, "Show Archive", in the History menu. No shortcut;
  - the command `library.show`, "Library", used by the sidebar's Library button. It opens the section used
    last, else Archived Tabs;
  - the settings pane "Archive" (`id "archive"`, order 35);
  - the command bar provider "Archived" (`id "archive"`, order 10).
- `AutoArchiver` (internal): the schedule and the sweep.
- `ArchivePolicy` and `ArchiveInterval` (internal): which tabs are due, and the interval choices.
- `ArchiveModel` and `ArchiveView` (internal): the Library section's state and view.

Archiving itself (closing the engine tab, removing the sidebar item, writing the archive row) is
`TabManager.archive(_:reason:)` in AppShell. The archive rows live in BrowserCore.

## Dependencies

- May depend on BrowserCore, EngineKit (public protocols only), AppShell (registries) and DesignSystem.
- Never depends on another feature module.
- No third-party dependencies of its own (GRDB comes in through BrowserCore).

## Tests

```sh
cd Packages/Archive && swift test
```

The tests cover the archive policy (pinned tabs, folders, "never", protected tabs, the idle limit), the full
flow with a 1-minute debug interval and restore, time on screen counting as use, the launch sweep keeping the
remembered tab, the old saved debug setting being removed, the all-spaces setter, new spaces taking the shared
limit, the archive list (grouping, search, delete, purge), and registration of commands, the Library section,
the settings pane and the command bar provider.

Try it by hand with a scratch data folder, so your own tabs are not archived:

```sh
KEYSTONE_DATA_DIR=/tmp/keystone-archive KEYSTONE_ARCHIVE_DEBUG_MINUTES=1 \
  build/DerivedData/Build/Products/Debug/Keystone.app/Contents/MacOS/Keystone
```

## More

- [Phase 8: archive](../../docs/phases/08-archive.md)
- [Request: camera and microphone capture state](../../docs/requests/08-archive.md)
- [Architecture](../../docs/ARCHITECTURE.md)
