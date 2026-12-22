# Spaces

Feature module for spaces and profiles: the space switcher, creating, editing
and deleting spaces, switching between them, moving tabs, and managing
profiles.

## What it does

- **Spaces.** Each space has a name, an icon (an SF Symbol or an emoji), a
  colour from a fixed palette and a profile. Colours are kept in the setting
  `spaces.colors` (space id to hex).
- **Switcher.** One icon per space in the sidebar's bottom bar; the active one
  is drawn in its colour. Click to switch, right-click to edit or delete.
- **Switching.** Ctrl+1…8 go to that space and Ctrl+9 to the last one. ⌥⌘← and
  ⌥⌘→ go to the previous and next space, without wrapping. A two-finger
  horizontal swipe over the sidebar drags its content and snaps to the next
  or previous space, or back.
- **New and Edit Space sheets.** Name, icon (with suggested symbols), colour
  and profile: an existing one or a new one. When Theming is installed, its
  picker appears in the sheet through `registry.spaceThemeEditor`. A new space
  goes after the active one and becomes active.
- **Delete Space.** Asks first; the space's tabs are archived into a
  neighbouring space. The last space cannot be deleted.
- **Move Tab to a space.** One command per space. When the target space uses
  another profile, a warning says the page will reload and you may be signed
  out.
- **Library section.** Lists spaces to switch to, create, edit or delete.
- **Profiles settings.** Rename profiles, see which spaces use each, and
  delete a profile no space uses (its data directory is removed).

## Main types

- `SpacesFeature`: the `KeystoneFeature` (id `spaces`). It registers:
  - in a "Spaces" menu: `space.new` "New Space…", `space.edit` "Edit Space…",
    `space.delete` "Delete Space…", `space.next` "Next Space" (⌥⌘→),
    `space.previous` "Previous Space" (⌥⌘←), and `space.switch.1`…`space.switch.9`
    (Ctrl+1…Ctrl+9), whose titles follow the space names;
  - `space.moveTab.<space id>` "Move Tab to <name>" for each space (command bar
    only), kept in step as spaces change;
  - the sidebar section `spaces.switcher` (bottom bar), the Library section
    `spaces` and the settings pane `profiles`.
- `SpacesController`: creates, edits, deletes and switches spaces; renames and
  deletes profiles; keeps space colours.
- `SpaceColor`, `SpaceDraft`: the colour palette and what the sheet edits.
- `SpaceSwipe`: the two-finger swipe over the sidebar. It posts its progress
  so themes can follow it.
- `SpaceSwitcher`, `SpaceSheet`, `SpaceMenu`, `SpaceIcon`, `SpacesLibraryView`,
  `ProfilesSettingsView`: the views.

## Dependencies

- May import BrowserCore, EngineKit (public protocols only), AppShell and
  DesignSystem.
- Must not import any other feature module, or `EngineKitCEF`. Theming plugs
  its picker in through an AppShell registry, not by import.
- Moving tabs, deleting spaces and profiles go through `TabManager`
  (`moveToSpace`, `deleteSpace`, `deleteProfile`, `moveChangesProfile`).

## Tests

```sh
cd Packages/Spaces && swift test
```

The tests use `FakeEngine` and an in-memory store. They cover registration
without shortcut conflicts, the Library section (and swipes blocked while it
is open), spaces with their own profiles and switching between them, the
profile warning when moving a tab, deleting spaces and profiles, the swipe's
tracking and snap decisions, and colour parsing.

## More

- [Phase 7: Spaces and profiles](../../docs/phases/07-spaces.md)
- [Architecture](../../docs/ARCHITECTURE.md)
