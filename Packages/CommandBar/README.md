# CommandBar

Feature module for the command bar (⌘T / ⌘L) and the History window (⌘Y).

## What it does

- **Command bar.** A native panel shown through `OverlayHost`, centred near
  the top of the window, or dropped down from the sidebar's URL bar when it
  is clicked. ⌘T opens results in a new tab; ⌘L starts with the current tab's
  URL and loads results in place.
- **Results as you type**, in fixed groups:
  1. Up to two top rows: a search row naming the configured engine, and an
     address row (autocomplete to a known address, or "Go to" the typed URL).
     The address row comes first when the text is itself an address, or
     when it starts the address of a site visited often enough to autofill
     (`SiteAutofill`, Firefox's rule: a Favorite, a pinned tab, or a site
     visited at least as much as the median site). Otherwise search is first.
  2. Switch to Tab (tabs in every space).
  3. Pinned and Favorites.
  4. History, skipping URLs already shown as tabs.
  5. Results from other features (`FeatureRegistry.commandBarProviders`), each
     under its own heading.
  6. Commands from the command registry, with their shortcut.
  7. Search suggestions (Google, DuckDuckGo or Bing; none for other engines),
     debounced and fetched without cookies.
- **Ranking.** Match quality first (prefix, then word, then fuzzy), URL
  matches above title matches, then visit count and recency. Tabs in the
  current space rank higher. Groups are capped (tabs 5, pinned 4, history 6,
  commands 4, suggestions 4). An empty query shows recent tabs. Ranking uses
  the 3,000 most recent history entries.
- **Keys.** ↑/↓ move (wrapping), Enter opens, ⌘Enter opens in a background
  tab, Tab or → complete the field to the highlighted address, Esc closes.
- **History window.** Entries grouped by day, full-text search, open, copy
  URL, delete an entry, and clear the last hour, today, last 7 days or all.
- **Reopen Closed Tab.** Restores the most recently closed or cleared tab,
  from any space, into its own space. Tabs archived automatically are skipped.

## Main types

- `CommandBarFeature`: the `KeystoneFeature` (id `command-bar`). It registers
  these commands; the first two use AppShell's built-in ids, so they replace
  them:
  - `tab.new` "New Tab" (⌘T, File menu);
  - `address.focus` "Open Location…" (⌘L, File menu);
  - `tab.reopen` "Reopen Closed Tab" (⇧⌘T, File menu);
  - `history.show` "Open History" (⌘Y, History menu);
  - `commandbar.location.sidebar`: the sidebar URL bar's click (no menu, no
    shortcut).
- `CommandBarPresenter`: shows the panel and the History window.
- `CommandBarModel`, `CommandBarView`, `CommandBarLayout`: the bar's state,
  view and centred or anchored layout.
- `ResultBuilder`, `CandidatePool`, `CommandBarResult`: build the grouped list.
- `Ranking`: pure matching and scoring.
- `SiteAutofill`: which site, if any, takes the top row for a half-typed address.
- `SuggestEndpoint`, `SuggestionFetcher`, `SearchEngineName`: suggestions.
- `HistoryModel`, `HistoryWindowController`: the History window.

## Dependencies

- May import BrowserCore, EngineKit (public protocols only), AppShell and
  DesignSystem.
- Must not import any other feature module, or `EngineKitCEF`. Other features
  add results through `commandBarProviders` and commands through the command
  registry.

## Tests

```sh
cd Packages/CommandBar && swift test
```

The tests use `FakeEngine` and an in-memory store. They cover ranking and
typed URL forms, the order of top rows, group order and caps, switching to
tabs across spaces, ⌘L and ⌘Enter, arrow keys, Tab and → completion, running
commands, provider results, the anchored placement under the URL bar,
Reopen Closed Tab, the History window (grouping, search, clearing,
deleting), and suggest endpoints, parsing and debouncing.

## More

- [Phase 6: Command bar and history](../../docs/phases/06-command-bar.md)
- [Architecture](../../docs/ARCHITECTURE.md)
