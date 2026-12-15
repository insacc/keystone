# Phase 18A: Notes

Phase 18 is built one item per session. This session built **A, Notes**.
**B, Sync** is dropped for now.

## What was built

- **Notes are sidebar items** of kind `.note`. Each stores its body in the
  item's payload (`NoteContent`): RTF, base64-encoded, plus plain text for
  search. The sidebar title follows the note's first non-empty line;
  Rename overrides it.
- **Native rich-text editor in the page area** (`NoteEditorView`, an
  `NSTextView`):
  - fonts (the font panel), bold, italic and underline (Format menu:
    ⌘B / ⌘I / ⌘U, active while a note is being edited);
  - automatic links, smart quotes, undo, and the find bar (⌘F);
  - it saves 0.5 s after typing stops, and when the editor leaves the
    screen.
- **Creating a note:** "New Note" (⌃⌘N, File menu, command bar), or the
  sidebar's + menu.
- **Behaves like a tab:**
  - pin and unpin, drag into folders, move to a space, rename;
  - Close only closes its page, like a pinned tab;
  - "Delete Note…" (with confirmation) is in its context menu;
  - notes are never auto-archived.
- **Search:** the command bar's "Notes" section matches every note in
  every space by title and text, and shows an excerpt and the space.
  Choosing one opens it, switching space if needed.

Supporting commits (on main):
- AppShell: `TabManager.activate` accepts notes; they have no engine
  tab, and `registry.pageContent` shows the editor.
- Sidebar:
  - a note icon, and "Untitled Note" until the note has a title;
  - the menu for items without a URL (pin, rename, move, close);
  - New Note in the + menu.

Notes chain onto `registry.pageContent`: their editor comes first, then any
earlier provider (Split View). The Extras feature must stay installed after
Split View in `App/Sources/Features.swift`, which it is.

## How to test

```sh
cd Packages/Extras && swift test     # rich text round trip, persistence, search, pin and fold, delete
scripts/check.sh
```

Manual (agreed acceptance):

1. Press ⌃⌘N, or use + → New Note. Type a title line and some text, and
   make a word bold (⌘B) and another italic (⌘I).
2. Quit (⌘Q) and relaunch: the note is in the sidebar with its title, and
   the formatting is intact.
3. Press ⌘T or ⌘L and type a word from the body: the note shows under
   "Notes". Press Return and it opens.
4. Right-click the note → Pin, then drag it into a folder in Pinned.

## What is left

- 18B, Sync between Macs: dropped for now (decided 2026-12-13). Re-importing
  from another browser (Phase 15) covers moving a setup across in the
  meantime. If it comes back, it needs its own session and acceptance checks.
- Images and attachments are not supported (`importsGraphics` is off),
  and there are no checklists.
