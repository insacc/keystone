# Phase 10: Split View

## What was built

A split is a sidebar item of kind `.split` whose child tabs (2–4) show side
by side in the page area. It is one sidebar row with its tabs' favicons side
by side and their titles joined with " | ".

- **SplitLayout** (payload of the split item): orientation (horizontal =
  side by side, vertical = stacked) and per-pane ratios. Stale ratios fall
  back to equal shares; every pane keeps at least 280 pt.
- **SplitController**: `drop(_:on:edge:)` makes a split at the target's
  place (or adds to the target's split, max four), `addPane`, `closePane`
  (archives the tab; one left unwraps to a normal tab), `separate`,
  `setRatios`, `toggleOrientation`, `splitWithRecent`.
- **SplitContainerView**: an `NSSplitView` of rounded pane cards hosting
  each tab's view, with a slim header (site) and a hover X. Dividers are
  draggable and clamped to the 280 pt minimum; ratios are saved 300 ms
  after a drag. The focused pane has an accent outline.
- **Focus**: a click in a pane activates its tab, so the URL bar, find,
  reload and other shortcuts act on it. AppShell remembers the focused pane
  per split (`focusedPane`), so returning to a split restores it.
- **Drag to split**: while a sidebar tab is dragged (`SidebarDrag.began`),
  a transparent overlay panel over the page shows drop zones for the left,
  right and bottom edges, highlighted under the cursor. Dropping splits the
  active tab (or adds to its split).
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
cd Packages/SplitView && swift test     # 4 tests, incl. the acceptance flow
scripts/check.sh
```

Manual (acceptance):

1. Open three sites. Drag the second from the sidebar onto the right edge of
   the page: the right half highlights; drop. Drag the third onto the bottom
   or right: three panes.
2. Drag the dividers; panes stop at 280 pt. Click each pane: the outline and
   the URL bar follow.
3. Quit and relaunch: the split row, its panes and the ratios come back.
4. Drag a fourth tab in. A fifth is refused (no drop zones).
5. Hover a pane and click its X until one is left: it becomes a normal tab.
6. ⇧⌘D on a tab splits it with the most recent other tab; right-click the
   split row, "Separate".

## What is left

- Drop zones cover the page edges only; dropping onto the sidebar row of a
  split to join it is not supported (drop on the page while the split is
  active instead).
- Pane reordering by dragging inside the split is not implemented.
- The drag feel (zone sizes, highlight) has only been checked in code and
  tests, not by hand.
