# Phase 10: Split View

## What was built

A split is a sidebar item of kind `.split` whose child tabs (2–4) show side
by side in the page area. It is one sidebar row with one tile per tab
(favicon and title); clicking a tile focuses that pane. A renamed split shows
its tabs' favicons and its name instead.

- **SplitLayout** (payload of the split item): orientation (horizontal =
  side by side, vertical = stacked) and per-pane ratios. Stale ratios fall
  back to equal shares. Every pane keeps at least 280 pt, or an equal share
  when the page is too small for that (`minimumLength`).
- **SplitController**: `drop(_:on:edge:)` makes a split at the target's
  place (or adds to the target's split, max four), `dropActive` (the active
  tab dropped on its own page), `addPane`, `closePane`, `separate`,
  `setRatios`, `toggleOrientation`, `splitWithRecent`.
- **Closing a pane** (its X, or ⌘W, which the feature registers over
  AppShell's `tab.close`): a sibling is focused first, so you stay in the
  split. A Today tab is archived; a pinned one stays in Pinned below the split
  and unloads. One pane left turns back into a normal tab.
- **SplitContainerView**: an `NSSplitView` of separate rounded cards hosting
  each tab's view, with a slim header (site) and a hover X. The 8 pt gaps show
  the space's theme and are draggable, clamped to the minimum on both
  sides (with no room to spare they do not move). Ratios are saved 300 ms after
  a drag, and only then: the split view's own layout passes (`arrange`) never
  count as a resize, or launching would save zero-size panes. The focused pane has an accent outline, the others the
  page card's hairline. The container is a `DrawsOwnPageCards` view, so
  AppShell's `PageContainerView` leaves out its single card.
- **Focus**: a click in a pane activates its tab, so the URL bar, find,
  reload and other shortcuts act on it. AppShell remembers the focused pane
  per split (`focusedPane`), so returning to a split restores it.
- **Drag to split**: while a sidebar tab is dragged (`SidebarDrag.began`),
  an overlay panel tints the page faintly and takes drops anywhere on it, the
  middle included (Arc). For a new split the top and bottom 25% stack the
  panes and the rest is left or right half; an existing split only offers its
  own direction. The highlight is the share the new pane gets. Dropping splits
  the active tab (or adds to its split). Dragging the active tab itself splits
  it with the most recent other tab, and it keeps focus. The overlay must never be fully
  transparent: macOS passes drags through clear window areas, so the zones
  would not react and Chromium underneath would take the drop and load the
  dragged tab's URL. When the drop cannot split (the only tab, the focused
  pane's own tab, or a split that already has four panes) the overlay still covers the page, with a
  fainter tint and no highlights, and refuses the drop.
- **Commands**: "Split View with Recent Tab" ⇧⌘D, "Separate Split View",
  "Toggle Split View Layout" (View menu and command bar).
- **Sidebar context menu** (via `sidebarItemMenu`): "Open in Split View"
  on tabs, "Separate" and "Toggle Layout" on splits. Splits can be pinned,
  renamed, moved to a space and closed like tabs.
- Auto-archive treats a split as one item (Phase 8 change): a split is due
  when its freshest pane is, and stays while any pane is active or audible.

Supporting changes on other branches (already on main): AppShell page
groups, `pageContent`, `sidebarItemMenu`, `SidebarDrag` (Phase 3); split
rows, drag notifications and menu entries (Phase 5); split-aware
auto-archive (Phase 8).

## How to test

```sh
cd Packages/SplitView && swift test     # incl. the acceptance flow
scripts/check.sh
```

Manual (acceptance):

1. Open three sites. Drag the second from the sidebar into the middle of the
   page: the half under the cursor highlights; drop. Drag the third onto the
   right: three panes.
2. Drag the gaps; panes stop at 280 pt. Click each pane, then each tile of the
   sidebar row: the outline and the URL bar follow.
3. Quit and relaunch: the split row, its panes and the ratios come back.
4. Drag a fourth tab in: at the default window size all four are equally
   wide. A fifth is refused (no highlights) and no pane navigates.
5. With other tabs below the split, close the last pane with its X, then press
   ⌘W until one is left: focus stays in the split, then that pane is a normal
   tab. In a pinned split the closed tab stays in Pinned, unloaded.
6. ⇧⌘D on a tab splits it with the most recent other tab; right-click the
   split row, "Separate".
7. Drag the active tab onto its own page, near the top: it takes the top half,
   the most recent other tab the rest. Press Escape mid-drag, or drop back on
   the sidebar: no split and no tint remains. With one tab open the drop is
   refused and the page does not reload.
8. Hide the sidebar, reveal it on hover and drag a row within it: rows still
   reorder.
9. Split and separate two loaded tabs ten times: no pane is ever blank.

## What is left

- Dropping onto the sidebar row of a split to join it is not supported (drop
  on the page while the split is active instead).
- Pane reordering by dragging inside the split is not implemented.
- Still to check by hand: a drag with the real mouse (the live check fed the
  drop overlay directly), Escape mid-drag, clicking a sidebar tile, and a
  side-by-side comparison with Arc. The 25% top and bottom zones are
  Keystone's choice; Arc's exact sizes are unknown.
