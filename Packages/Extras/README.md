# Extras

Feature module for notes in the sidebar and for the bug report and feedback
form.

## What it does

- **Notes.** A note is a sidebar item of kind `.note`, shown as a native
  rich-text editor in the page area. It supports fonts, bold, italic,
  underline, automatic links, undo and find. It saves half a second after
  typing stops and when the editor leaves the screen. The sidebar title
  follows the note's first non-empty line.
- **Notes behave like tabs.** They can be pinned, put in folders, moved to a
  space and renamed. "Delete Note…" in the sidebar menu asks first.
- **Searching notes.** The command bar has a "Notes" section that matches
  every note in every space by title and text. The Library has a Notes
  section to search, open, create and delete notes.
- **Report a Bug and Send Feedback.** In the Help menu and the command bar.
  Builds with a feedback destination (Release builds with
  `KEYSTONE_FEEDBACK_PROJECT` set) show a form that sends the report in one
  request. Builds without one (development builds, forks) open a prefilled
  GitHub issue in a new tab instead. Reports hold only what the user typed,
  plus the app version, macOS version and architecture. Attaching a window
  picture is built but turned off until the destination accepts attachments.
- **Open-Source Licenses.** In the Help menu and the command bar: opens the
  license page bundled in the app (`Contents/Resources/Acknowledgements`,
  filled by `scripts/bundle-licenses.sh`) in a new tab. Builds without that
  folder (tests, demos) have no such command.
- Sync between Macs is not built.

## Main types

- `ExtrasFeature`: the `KeystoneFeature` (id `extras`). It registers:
  - `note.new` "New Note" (⌃⌘N, File menu);
  - in a "Format" menu, active while a note is being edited: `note.bold`
    (⌘B), `note.italic` (⌘I), `note.underline` (⌘U);
  - `feedback.bug` "Report a Bug…" and `feedback.feedback` "Send Feedback…"
    (Help menu, no shortcut);
  - `help.licenses` "Open-Source Licenses" (Help menu), see `Acknowledgements`;
  - the command bar provider `notes`, the sidebar item menu `notes`, and the
    Library section `notes`;
  - `registry.pageContent`, chained: the note editor first, then any earlier
    provider (Split View). Extras must be installed after SplitView in
    `App/Sources/Features.swift`.
- `NoteStore`, `NoteContent`: create, read and save notes. The body is the
  item's payload: RTF (base64) plus plain text for search.
- `NoteEditorView`, `NoteTextView`: the editor.
- `NotesLibraryModel`, `NotesLibraryView`, `NoteSummary`: the Library section
  and the summaries the command bar lists.
- `Feedback`: the two commands, the report kinds and the GitHub issue URL.
- `FeedbackModel`, `FeedbackView`, `FeedbackWindow`: the form. A draft is kept
  while the app runs, so closing the window or a failed send loses nothing.
- `FeedbackDestination`, `FeedbackSender`, `FeedbackReport`: send one report
  as a single POST, never retried.
- `WindowCapture`: a JPEG of one of Keystone's own windows.

## Dependencies

- May import BrowserCore, EngineKit (public protocols only), AppShell and
  DesignSystem.
- Must not import any other feature module, or `EngineKitCEF`. Notes reach the
  command bar through `commandBarProviders` and the page area through
  `pageContent`, both AppShell registries.
- No analytics or feedback SDK: nothing is sent unless the user presses Send.

## Tests

```sh
cd Packages/Extras && swift test
```

The tests use `FakeEngine` and an in-memory store. They cover registration,
the rich-text round trip and title line, notes persisting, search and
behaving like tabs, the Library section, leaving other page content alone,
and feedback: the destination, what a request holds, send errors, keeping
the draft, and the prefilled GitHub issue.

## More

- [Phase 18: Notes](../../docs/phases/18-notes.md)
- [Architecture](../../docs/ARCHITECTURE.md)
