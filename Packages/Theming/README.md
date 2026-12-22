# Theming

Per-space themes for the browser chrome. Theming is a feature module: it keeps
DesignSystem's `Palette` on the active space's theme and supplies the theme
picker in the space sheet.

## What it does

- Each space can have a theme, stored as JSON in `Space.theme`:
  - one to three colours (one is solid, more make a gradient);
  - intensity, from subtle and translucent to vivid;
  - appearance: auto, light or dark;
  - film grain over the sidebar.
- A space without a theme gets a two-tone gradient made from its Spaces colour
  (the `spaces.colors` setting). A space with no colour either gets one of eight
  default colours, picked by its position in the space list.
- Derives every chrome colour from the theme and keeps text readable: label text
  reaches 4.5:1 on every gradient stop and on a selected row, and the accent
  reaches 3:1.
- Applies the active space's palette, and gives every space its own accent
  (`Palette.spaceAccents`).
- Cross-fades when the active space changes, and follows the fingers during a
  space swipe (`SpaceTransition` notifications).
- Auto themes follow the app's effective appearance and the system's light or
  dark setting.
- The picker: a colour field with up to three draggable dots, add and remove,
  eight presets, Reset, an intensity slider, an appearance switch, a grain toggle
  and slider, and a live miniature sidebar.

The palette itself is drawn by AppShell (the themed background) and other
modules that read `Palette`.

## Main types

- `ThemingFeature` (`id = "theming"`). It registers no commands or settings
  panes. It starts a `ThemeController` and installs
  `registry.spaceThemeEditor`, which the space sheet shows.

Internal types:

- `SpaceTheme`: the stored theme, its presets and the theme made from a plain colour.
- `ThemeDerivation`: a pure function from a theme to a DesignSystem `ThemePalette`.
- `ThemeController`: watches `TabManager` and applies palettes.
- `ThemeEditorView` and `ThemePreview`: the picker.

## Dependencies

Theming may import BrowserCore, EngineKit (public protocols only), AppShell
(registries and `TabManager`) and DesignSystem. It never imports another feature
module. It reads the Spaces feature's colours from the shared `spaces.colors`
setting, not from the Spaces module.

## Tests

```sh
cd Packages/Theming && swift test
```

The tests cover installing into the registry, a contrast sweep over many themes
(presets, gradients, intensities, appearances, system light and dark), themes
following their settings, default gradients for spaces without a colour, and the
palette following the active space and swipes.

## More

- [Phase 13: Space themes](../../docs/phases/13-themes.md)
- [Architecture](../../docs/ARCHITECTURE.md)
