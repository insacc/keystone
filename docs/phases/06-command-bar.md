# Phase 6: Command bar and history

## What was built

**History recording**
TabManager already records it (Phase 3). Every finished top-level http(s) load is stored once per URL change, per profile, and later title changes update the entry. This phase adds the reading side.

**History window** (⌘Y, `history.show`)
- Entries are listed by day, newest first.
- Search uses BrowserCore's FTS5 index.
- Double-click opens an entry in a new tab. Its context menu has Open, Copy URL and Delete from History.
- "Clear…" offers last hour, today, last 7 days or all history, with a confirmation.

**Command bar** (`CommandBarModel`, `CommandBarView`, `CommandBarPresenter`)
- ⌘T opens it for a new tab. ⌘L opens it on the current tab, prefilled with that tab's URL, and loads results in place.
  - It registers under the same command ids as AppShell's built-ins (`tab.new`, `address.focus`), so it replaces them.
- The panel is about 640 pt wide and centred near the top of the window, shown through `OverlayHost`.
  - It is a blurred card with rounded corners and a shadow.
  - Esc or a click outside closes it. The empty part of the panel lets clicks through.
- Results appear as you type, in fixed groups:
  1. Up to two top rows; the first is selected, so Enter runs it.
     - Search row: "Search “…” with Google", naming the configured engine ("Search for “…”" for a custom one). Always present, and first for ordinary text.
     - Address row: a tab/favorite/history address that starts with exactly what was typed (autocomplete; a page at exactly the typed address wins over deeper pages), else "Go to" the typed URL or domain, else no row. It comes first when the text is itself an address (`kagi.com`, `localhost:3000`, a full URL), was completed with Tab or →, or autofills a site (below).
     - Site autofill, as in Firefox and so Zen (`SiteAutofill`): when the text is one token with no `/`, `?` or `#`, and starts a known site's host (scheme and `www.` ignored, the host not typed in full), the site whose visits score highest takes the address row, first, and Enter opens the site's root (`git` opens `github.com`, not a page under it). A site qualifies when it is a Favorite or a pinned tab (Keystone's bookmarks), or its score is at least the median site's. Scores use Firefox's frecency weights by visit age: 100 under 4 days, 70 under 14, 50 under 31, 30 under 90, 10 after. Rarer sites leave search first. History does not list the autofilled page again.
     - Title-only, mid-address and fuzzy matches never become the address row; they stay in their groups below.
  2. Switch to Tab: tabs in every space. Rows show only the title, with no URL or space name.
  3. Pinned and Favorites (pinned tabs that are not loaded, and favorites).
  4. History, skipping URLs already shown as tabs.
  5. Commands from `CommandRegistry`, matching title or keywords, with their shortcut shown.
  6. Suggestions from the search engine's suggest endpoint (Google, DuckDuckGo or Bing; none for Kagi or custom engines).
     - Requests are debounced by 120 ms and stale ones are cancelled.
     - They go through an ephemeral session with no cookies.
- Ranking (`Ranking`, unit-tested):
  - Match quality comes first: prefix > word prefix or substring > fuzzy.
  - An address match beats a title match.
  - Within the same quality, visit count (capped) and recency (about 10 points per day for 20 days) decide.
  - Each group is capped (tabs 5, pinned 4, history 6, commands 4, suggestions 4).
  - With an empty query the bar shows recent Today tabs.
- Keys:
  - ↑ and ↓ move the selection (it wraps around).
  - Enter opens; ⌘Enter opens a URL in a background tab.
  - Tab completes the field to the highlighted result's address. On the search row it completes to the address row's page, if there is one. When the top row is a typed address, it completes to the best matching known page, if there is one. → does the same when the caret is at the end of the text, or when all the text is selected and a row other than the first is highlighted.
  - Esc closes.

**Commands registered**
- New Tab ⌘T, Open Location ⌘L.
- Reopen Closed Tab ⇧⌘T: the newest archive entry from any space whose reason is not `auto` (so cleared
  tabs count too), restored into its own space.
- `commandbar.location.sidebar`: the bar drops down from the sidebar's URL field.
- Results from other features come through `commandBarProviders` (Notes uses it).
- Copy URL ⇧⌘C belongs to Essentials (`tab.copyURL`), not this module.
- Open History ⌘Y.
- Toggle Sidebar (⌘S, AppShell), Clear Today Tabs (Sidebar) and Settings (⌘,, AppShell) already existed and show up in the bar.

**Small follow-ups in other modules** (separate commits)
- AppShell: `rebuildMenu` no longer crashes before `NSApplication` exists.
- AppShell: launching with no tab runs `tab.new`, so the command bar opens.
- Sidebar: "+ New Tab" runs `tab.new`.

## How to test

```sh
cd Packages/CommandBar && swift test   # 34 tests
scripts/check.sh
```

Covered by the tests:
- Ranking order.
- Typed URL forms.
- Address beats title; recency and visits break ties.
- The search row is first for ordinary text and for the start of a rarely visited site, which is second.
- The start of a frequently visited site, a Favorite or a pinned tab autofills the site's root first; Enter opens it in a new tab.
- Only a single host-like token autofills; the threshold is the median site's score.
- A typed address is first, with the search row second.
- The search row names the configured engine.
- An open tab offers Switch to Tab, including across spaces.
- ⌘L loads in place; ⌘Enter opens in the background.
- Arrow keys wrap; Tab autocompletes.
- → accepts the highlighted URL only at the end of the text, and Enter then opens exactly that URL.
- Commands run from the bar.
- Reopen Closed Tab works.
- History grouping, search, clearing a range and deleting an entry.
- Group order and caps.
- Suggest endpoints and parsing, and the debounce delivering only the last query.

Manual:
- ⌘T, type the start of a site you visit often (`git`): the site's root is the first row and Enter opens it; "Search “git” with Google" is second (↓ then Enter searches). Add a space (`git `) and search is first again.
- Type the start of a site visited once long ago: search stays first, the site second.
- ⌘L then Enter reloads the page instead of searching.
- Type an open tab's title: "Switch to Tab".
- Type "toggle": Toggle Sidebar runs.
- ⌘Y opens History.

## Left for later

- Firefox also fills the completed host into the field itself, selected after the caret; Keystone shows it as the top row only. It also learns from picks (adaptive history: what was chosen after typing the same text), which needs a stored input history.

- History uses the 3,000 most recent entries in memory for ranking. Older pages appear only in the History window's full-text search.
- Suggestions support Google, DuckDuckGo and Bing. A custom engine needs its own suggest URL setting.
- The bar acts on one window (the only one, for now).

## Requests filed

None.
