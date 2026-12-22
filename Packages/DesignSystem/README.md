# DesignSystem

Shared look and feel for Keystone's browser UI. It is a core module that every UI module may use: colours,
layout metrics, corner radii, the shared control style, Library list components and the favicon cache.

## What it does

- Holds the semantic colours of the chrome. `Palette.current` follows the active space's theme, and
  `Palette.didChange` tells views when it changes (cross-fade on a space switch, or follow at once during a swipe).
- Provides colour math for themes: hex parsing, mixing, alpha compositing, HSB, and WCAG luminance and contrast.
- Defines shared layout constants: sidebar and Library widths, minimum and default window size.
- Defines one set of corner radii, chosen by what a surface is, always on the continuous curve.
- Gives every control the same hover wash, press state and timing, in SwiftUI and in AppKit.
- Provides the building blocks of the sidebar's Library sections: pane, row, group header, empty state and menu.
- Loads and caches site icons for every view that shows a page, on disk between launches.

## Main types

- `Palette`: the active `ThemePalette`, the theme accent, per-space accents, and `apply(_:themed:animated:)`.
- `ThemePalette`: every colour the chrome draws with (gradient, hover, selected, text, icon, accent, grain);
  `.system` means no theme, and `blended(with:_:)` mixes two palettes.
- `RGBAColor`: a plain, `Sendable` sRGB colour.
- `Metrics`: layout constants.
- `CornerRadius`: `none`, `image`, `control`, `row`, `card`, `panel` and `capsule(height:)`, plus
  `RoundedRectangle.continuous(_:)` and `CALayer.applyCornerRadius(_:)`.
- `Interaction`: shared opacities, press scale, timing and hold delay for controls.
- `ChromeButtonStyle`, `ChromeIconButton`, `ChromeHover`, `ChromeTile`, `TileSurface`: SwiftUI controls and modifiers.
- `ChromeButton` (an `NSButton`, with optional press-and-hold) and `InteractionWash` (a layer): the AppKit versions.
- `LibraryPane`, `LibraryRow`, `LibraryGroupHeader`, `LibraryEmptyState`, `LibraryMenu`: Library section parts.
  Lists keep overlay scrollers whatever the system setting.
- `FaviconCache.shared`: icons by URL. Falls back to the site's `/favicon.ico`, then to the icon the site's
  home page declares. Retries when the connection fails or the network changes. `keepIcons(in:)` stores icons
  on disk and drops files not written for 180 days; `removeSavedIcons(since:)` clears them.

## Dependencies

- Depends on nothing else in Keystone.
- Uses only Apple frameworks (AppKit, SwiftUI, QuartzCore). No third-party dependencies.

## Tests

```sh
cd Packages/DesignSystem && swift test
```

The tests cover colour math and palette blending, the metrics, the hover and press wash in SwiftUI and AppKit,
tile opacities, the press-and-hold button, Library lists keeping overlay scrollers, and the favicon cache:
finding icon links in HTML, saving across relaunches, clearing and expiry, `data:` icons, ports, and retries.

## More

- [Phase 3: app shell](../../docs/phases/03-app-shell.md)
- [Phase 5: sidebar](../../docs/phases/05-sidebar.md) (the Library that uses `LibraryComponents`)
- [Phase 13: themes](../../docs/phases/13-themes.md) (sets `Palette.current`)
- [Architecture](../../docs/ARCHITECTURE.md)
