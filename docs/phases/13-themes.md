# Phase 13: Space themes

## What was built

**Theme model** (`SpaceTheme`, JSON in `Space.theme`):
- One to three colours: one is solid, more make a gradient. Each colour is
  a point on a 2D field: hue across, light and soft at the top, deep and
  saturated at the bottom.
- Intensity (0 to 1).
- Appearance: auto, light or dark.
- Film grain (0 to 1).
- A space without a theme gets a two-tone gradient made from its Spaces
  colour (the `spaces.colors` setting). A space with no colour either gets
  one of 8 defaults, picked by its position in the space list.

**Palette derivation** (`ThemeDerivation.palette`): a pure function from a
theme to the DesignSystem `ThemePalette`:
- Outputs: the gradient stops, the sidebar opacity, hover, selected, text,
  secondary text, icons, accent, dark or light, and grain.
- The background stops are pushed toward white (light) or near-black
  (dark) until label text reaches 4.5:1. The check covers each stop
  composited over the sidebar material, and a selected row on it.
- Secondary text is made as faint as AA allows.
- The accent is adjusted until it reaches 3:1 on every stop.
- A unit test sweeps more than 300 combinations (presets, a grid of
  gradients, a yellow and a grey seed, four intensities, three appearances,
  system light and dark) and checks all of these ratios.

**Where it shows:**
- **Sidebar and window background** (AppShell `ThemedBackgroundView`,
  behind the sidebar content and around the page): the gradient, top to
  bottom.
  - At low intensity it sits on the `NSVisualEffectView` sidebar material
    at reduced opacity, so the sidebar stays translucent and tinted.
  - At full intensity it is solid.
  - The window's appearance switches to dark or light, so system text
    colours stay readable.
- **Auto themes** follow the app's effective appearance, so they update when
  macOS switches or when `NSApp.appearance` is set (the UI tour's
  `light-mode` step).
- **Film grain:** a Core Image noise tile blended (overlay) over the
  sidebar.
- **Command bar:** the selected row uses the space's accent.
- **Space switcher:** each space's icon uses its own theme accent.
- **Switching spaces** cross-fades in 300 ms (Core Animation). During a
  two-finger swipe the palette follows the swipe fraction
  (`SpaceTransition` notifications posted by Spaces). A cancelled swipe
  returns to the current colours.

**Picker** (in the space sheet, through `registry.spaceThemeEditor`):
- A colour field with up to three draggable dots, plus add and remove.
- Eight preset swatches and "Reset" (back to the space colour).
- An intensity slider, a light/auto/dark switch, and a grain toggle and
  slider.
- A live miniature sidebar drawn with the derived palette.

Supporting commits on other branches (all on main):
- DesignSystem colour tokens: `RGBAColor`, `ThemePalette`, `Palette`
  (this branch).
- AppShell: themed background, `SpaceTransition`, `spaceThemeEditor`
  (Phase 3).
- Spaces: theme in the sheet and draft, swipe progress, themed switcher
  (Phase 7).
- CommandBar: accent (Phase 6).

## How to test

```sh
cd Packages/Theming && swift test        # contrast sweep, settings, swipe blending, active space
cd Packages/DesignSystem && swift test   # colour maths, palette blending
scripts/check.sh
```

Manual (acceptance):

1. Edit a space (right-click its icon at the bottom of the sidebar, then
   Edit), pick a preset or drag the dots, and save. The sidebar and the
   window edge take the colours.
2. Give a second space a different theme and switch with ⌃1 / ⌃2: the
   colours cross-fade. Swipe with two fingers on the sidebar: the colours
   follow the fingers.
3. Set intensity low: the sidebar turns translucent with a tint. Turn on
   grain: a faint texture.
4. Switch macOS between light and dark (Auto themes follow), or force
   Dark in a theme: sidebar text stays readable.

## What is left

- How the result looks (the grain amount, gradient direction and fade
  timing) has only been checked in tests, not by eye.
- Only the chrome is themed. Web pages are not tinted, and the address
  bar uses the system colours under the chosen appearance.
