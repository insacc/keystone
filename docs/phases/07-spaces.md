# Phase 7: Spaces and profiles

## What was built (Packages/Spaces)

**Spaces**
- Each space has a name, an icon (SF Symbol name or emoji), a colour, and its own Pinned and Today sections. Favorites are shared.
- Colours live in the setting `spaces.colors` (space id → hex). `Space.theme` is left to Theming (Phase 13), which can read the colour from there.
- **Switcher**: one icon per space in the sidebar's bottom bar, with the active one tinted in its colour. Click to switch. Right-click to edit or delete.
- **Switching**:
  - Ctrl+1…8 switch to that space; Ctrl+9 goes to the last space.
  - ⌥⌘← and ⌥⌘→ go to the previous and next space. They don't wrap.
  - A two-finger horizontal swipe over the sidebar (`SpaceSwipe`) also switches. The sidebar content follows the fingers. It uses a scroll-phase event monitor and only takes horizontal-dominant gestures that start over the sidebar. Past the first or last space the drag rubber-bands. On release, 28% of the width or a flick commits: the content slides out, the space switches, and the new one slides in. Otherwise it snaps back.
  - Switching restores that space's last active tab (TabManager's `activeItemBySpace`).
  - The menu bar has a Spaces menu with all of the above.
- **Sheets**: New Space… / Edit Space… set the name, icon (field plus 12 suggested symbols), colour (9 swatches) and profile.
  - The profile can be any existing one, or "New Profile…" with a name.
  - A new space goes after the active one, and Keystone switches to it.
- **Delete Space…** asks for confirmation. The space's tabs are archived into the neighbouring space, where the Library can still find and restore them. The last space can't be deleted.
- **Move to Space**:
  - The sidebar context menu (Phase 5 commit 92ceaf0) and the command bar ("Move Tab to Work", one command per space) both use `TabManager.moveToSpace`.
  - The tab goes to the top of that space's Today, and the current space selects a neighbour.
  - If the target space uses another profile, a warning says you may be signed out there. The page then reloads in that profile when you next show it.

**Profiles**
- Each profile is an `EngineProfile` with its own storage directory under `<data>/Engine/<storageDir>`.
  - That is `~/Library/Application Support/Keystone/Engine/Profile-xxxx`, and the default profile uses `Engine/Default`.
  - It is not `Keystone/Profiles/<id>` as the brief suggested. CEF only accepts profile directories that are direct children of its root cache path (`Engine`).
  - The earlier `Engine/Profiles/<dir>` layout was silently rejected ("Cannot create profile"), so every profile fell back to the default one. Fixed in Phase 3 commit 7113aa5.
- Several spaces can share a profile.
- Settings › Profiles:
  - Rename a profile (press Return in the name field).
  - See which spaces use each profile.
  - Delete a profile no space uses. Deleting asks for confirmation, then clears its data directory. The last profile stays.

AppShell support (Phase 3 commit ea4dded):
- `TabManager.moveToSpace`, `deleteSpace(_:archivingInto:)`, `deleteProfile`, `adjacentSpace`, `profileList`, `storageURL(of:)` and `moveChangesProfile`.
- TabManager now follows profile changes.
- An engine tab whose space now uses another profile is recreated in that profile.
- `MainWindowController.sidebarContentView`.

## How to test

```sh
cd Packages/Spaces && swift test     # 6 tests
cd Packages/AppShell && swift test   # includes movingATabToAnotherProfileReloadsItThere
scripts/check.sh
```

The tests cover:
- Registration, with no shortcut conflicts.
- The acceptance setup: "Personal" on the default profile and "Work" on a new one.
  - Each space's tabs run in their own profile's storage.
  - Ctrl+1, next and previous switching, with no wrap.
  - Each space restores its own tab.
  - Command titles follow space names.
- The profile-change warning when moving a tab, including declining it.
- Deleting a space: cancelling, archiving its tabs into the neighbour, and refusing to delete the last one.
- Renaming and deleting a profile, which removes its data.
- The swipe's tracking and snap decisions.
- Colour parsing and draft validation.

Real app, checked here: two profiles in one data directory, each space opening a `file://` page that reads and then writes `localStorage`.
- Each profile saw only its own value.
- Each value survived a restart.

Manual acceptance:
1. Create "Work" with a new profile (bottom bar `+` › New Space, or the Spaces menu). Rename Home to "Personal" with Edit Space…, keeping the default profile.
2. Sign in to Gmail with a different account in each space. Quit and relaunch: both are still signed in.
3. Ctrl+1 and Ctrl+2 switch spaces. A two-finger swipe over the sidebar slides between them and snaps.

## Left for later
- Dragging a tab onto a space icon to move it there.
- Reordering spaces in the switcher.
- The swipe slides only the sidebar content. Arc also cross-fades the page.
- Custom colours beyond the palette. Theming (Phase 13) can extend `spaces.colors`.
