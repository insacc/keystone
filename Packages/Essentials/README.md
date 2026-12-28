# Essentials

Feature module for the everyday browser basics: find, zoom, downloads, page
context menus, permission prompts, full screen, print, opening files and the
tab shortcuts.

## What it does

- **Find in page.** A small native bar at the page's top-right with a match
  count and a match-case toggle. Enter and Shift+Enter step through matches.
- **Zoom.** Chrome's zoom steps (25% to 500%), remembered per site. A brief
  toast shows the new level.
- **Downloads.** Saved to ~/Downloads or a folder chosen in Settings, with
  unique names ("file (1).pdf"). Finished files get the `com.apple.quarantine`
  attribute. A bottom-bar button shows progress; its list offers open, Show in
  Finder, cancel, retry, copy link and clear. The Library has a Downloads
  section too. Records are not kept between launches.
- **Page context menus.** Native menus for links, images, selected text,
  editable fields (with spelling suggestions) and the plain page. Every menu
  ends with Inspect Element.
- **Permission prompts.** A native panel with Allow, Block and "Remember for
  this site". Decisions are remembered per site and profile and fed to the
  engine's `PermissionStore`.
- **HTML5 full screen.** The window goes full screen and the sidebar hides;
  both are restored on exit.
- **Print, Export as PDF, Copy URL and Open File.** Export as PDF currently
  opens the print panel.
- **Tab shortcuts.** ⌘1…⌘8 pick favorites then pinned tabs, ⌘9 the last tab,
  ⌃Tab / ⌃⇧Tab walk recently used tabs, ⌘D pins or unpins, ⌃⌘M mutes.

## Main types

- `EssentialsFeature`: the `KeystoneFeature` (id `essentials`). It registers:
  - commands: `find.show` (⌘F), `find.next` (⌘G), `find.previous` (⇧⌘G),
    `zoom.in` (⌘=), `zoom.out` (⌘-), `zoom.reset` (⌘0), `page.print` (⌘P),
    `page.exportPDF`, `file.open` (⌘O), `tab.copyURL` (⇧⌘C), `downloads.show`
    (⌥⌘L), `tab.togglePin` (⌘D), `tab.toggleMute` (⌃⌘M), `tab.nextRecent`
    (⌃Tab), `tab.previousRecent` (⌃⇧Tab), `tab.select1`…`tab.select8`
    (⌘1…⌘8) and `tab.selectLast` (⌘9);
  - the sidebar section `essentials.downloads` (bottom bar) and the Library
    section `downloads`;
  - settings panes `downloads`, `permissions` ("Site Permissions") and
    `shortcuts` (edits the menu commands' shortcuts, saved under the setting
    `shortcuts.overrides`, and flags conflicts);
  - the `TabEventHooks` `contextMenu`, `permission`, `downloadDestination`,
    `downloadUpdated` and `fullscreenChanged`.
- `FindModel` / `FindBarView`: find in page.
- `ZoomController`: per-site zoom (setting `essentials.zoomBySite`).
- `DownloadsModel`, `DownloadRecord`, `DownloadsButton`, `DownloadsList`,
  `DownloadsLibraryView`: downloads (setting `essentials.downloadsFolder`).
- `PageContextMenu`: builds the right-click `NSMenu` from `ContextMenuParams`.
- `PermissionsController`: prompts and remembered decisions (setting
  `essentials.sitePermissions`).
- `ShortcutsEditor`, `ShortcutRecorder`, `StoredShortcutOverride`: the Shortcuts
  pane's model, its key capture and the saved form.
- `TabSwitcher`: the numbered, recent and pin shortcuts.
- `Toaster`: short messages over the page's top-right corner.

## Dependencies

- May import BrowserCore, EngineKit (public protocols only), AppShell and
  DesignSystem.
- Must not import any other feature module, or `EngineKitCEF`.
- The find bar, toasts, prompts and downloads list are native panels shown
  through `OverlayHost`.

## Tests

```sh
cd Packages/Essentials && swift test
```

The tests use `FakeEngine`. They cover command and shortcut registration
without conflicts, the Library section, find, zoom steps and per-site memory,
context menu contents, image save with quarantine, downloads (unique names,
sanitized names, quarantine, cancel and retry), remembered permissions, the
⌃Tab walk and the ⌘1…⌘9 targets.

## More

- [Phase 9: Browser essentials and shortcuts](../../docs/phases/09-essentials.md)
- [Requests from Phase 9](../../docs/requests/09-essentials.md)
- [Architecture](../../docs/ARCHITECTURE.md)
