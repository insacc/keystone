# SplitView

Feature module for Split View: two to four tabs shown side by side (or
stacked) in the page area, kept as one row in the sidebar.

## What it does

- **Splits.** A split is a sidebar item of kind `.split` whose child tabs (2
  to 4) share the page. Its layout (orientation and each pane's share) is
  saved in the item's payload, so it comes back after a relaunch.
- **Panes.** Each pane is a rounded card with a slim header (the site and a
  close button on hover). The focused pane has an accent outline. The gaps
  between panes can be dragged; each pane keeps at least 280 pt when there is
  room. Ratios are saved 300 ms after a drag.
- **Focus.** Clicking a pane activates its tab, so the URL bar and shortcuts
  act on it.
- **Drag to split.** While a sidebar tab is dragged, a drop overlay covers the
  page. For a new split, the top and bottom 25% stack the panes and the rest
  is the left or right half; an existing split only offers its own direction.
  Dragging the active tab onto its own page splits it with the most recently
  used other tab. When a drop cannot split, the overlay still covers the page
  and refuses it, so the page does not load the dragged URL.
- **Closing a pane.** Its close button, or ⌘W. A Today tab is archived; a
  pinned one moves out below the split and unloads. One pane left becomes a
  normal tab.
- **Sidebar menu.** "Open in Split View" on tabs; "Separate" and "Toggle
  Layout" on splits.

## Main types

- `SplitViewFeature`: the `KeystoneFeature` (id `split-view`). It registers:
  - `split.withRecent` "Split View with Recent Tab" (⇧⌘D, View menu);
  - `split.separate` "Separate Split View" (View menu);
  - `split.toggleLayout` "Toggle Split View Layout" (View menu);
  - `tab.close` "Close Tab" (⌘W, File menu), replacing AppShell's: in a split
    it closes the focused pane;
  - the sidebar item menu entries above (`registry.sidebarItemMenu`);
  - `registry.pageContent` (the split's panes for a tab in a split) and
    `TabManager.pageGroup` (a pane brings its siblings on screen).
  - It also listens to `SidebarDrag.began` / `SidebarDrag.ended` to show the
    drop zones. The zones also close when the drag that reached them ends, or
    on the next mouse click, so a missing `ended` can't leave them over the page.
- `SplitController`: makes, joins, separates and closes splits, saves ratios
  and orientation, and finds the most recent other tab.
- `SplitLayout`, `SplitEdge`, `DropZones`: layout, minimum lengths and drop
  zone geometry (pure, unit-tested).
- `SplitContainerView`, `SplitPaneView`: the `NSSplitView` of panes. It is a
  `DrawsOwnPageCards` view, so AppShell leaves out its single page card.
- `DropZoneView`: the drop overlay, shown as a native panel through
  `OverlayHost`.

## Dependencies

- May import BrowserCore, EngineKit (public protocols only), AppShell and
  DesignSystem.
- Must not import any other feature module, or `EngineKitCEF`. Sidebar drags
  arrive as AppShell's `SidebarDrag` notifications, not through the Sidebar
  module.

## Tests

```sh
cd Packages/SplitView && swift test
```

The tests use `FakeEngine` and an in-memory store. They cover the layout
maths (ratios, minimum lengths, drop zones), making, joining, separating and
closing splits (Today and pinned panes), ⇧⌘D, dropping the active tab, the
sidebar menu entries, and the container's pane layout and divider limits.

## More

- [Phase 10: Split View](../../docs/phases/10-split-view.md)
- [Architecture](../../docs/ARCHITECTURE.md)
