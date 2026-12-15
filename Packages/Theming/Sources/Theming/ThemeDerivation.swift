import DesignSystem
import Foundation

/// Derives every chrome colour from a theme, keeping text readable (WCAG AA:
/// 4.5:1 for text, 3:1 for the accent) on every part of the background.
enum ThemeDerivation {
    static let textContrast = 4.5
    static let accentContrast = 3.0

    /// What the translucent sidebar material looks like underneath the theme.
    static let lightMaterial = RGBAColor(red: 0.925, green: 0.925, blue: 0.93)
    static let darkMaterial = RGBAColor(red: 0.17, green: 0.17, blue: 0.18)
    /// What dark themes fade toward.
    static let darkTone = RGBAColor(red: 0.07, green: 0.07, blue: 0.08)
    /// Black and white as AppKit draws label text (85% opaque).
    static let labelAlpha = 0.85

    nonisolated static func palette(for theme: SpaceTheme, systemIsDark: Bool) -> ThemePalette {
        let dark = theme.appearance == .dark || (theme.appearance == .auto && systemIsDark)
        let intensity = theme.intensity
        let ink = dark ? RGBAColor.white : RGBAColor.black
        let material = dark ? darkMaterial : lightMaterial
        // Low intensity: a light wash over the translucent material; high: solid colour.
        let opacity = min(1, 0.3 + intensity * 1.4)
        let tone = dark ? darkTone : RGBAColor.white
        // Keep more of the hue in dark mode so a space reads as coloured, like Arc,
        // instead of near-black. readable() still darkens as far as text contrast needs.
        let fade = dark ? 0.12 + 0.4 * (1 - intensity) : 0.2 + 0.7 * (1 - intensity)

        let selected = RGBAColor.white.withAlpha(dark ? 0.16 : 0.72)
        let colors = theme.dots.isEmpty ? [ColorField.color(x: 0.6, y: 0.05)] : theme.dots.map(\.color)
        let stops = colors.map { readable($0.mixed(with: tone, fade), dark: dark, opacity: opacity, selected: selected) }
        let surfaces = stops.map { $0.withAlpha(opacity).over(material) }
        let text = ink.withAlpha(labelAlpha)
        let hover = ink.withAlpha(dark ? 0.1 : 0.07)
        // Secondary text: as faint as AA allows on the worst surface (and on the selected row).
        let rows = surfaces + surfaces.map { selected.over($0) }
        var secondary = ink.withAlpha(0.55)
        while rows.contains(where: { secondary.over($0).contrast(with: $0) < textContrast }), secondary.alpha < 1 {
            secondary = ink.withAlpha(min(secondary.alpha + 0.05, 1))
        }
        return ThemePalette(
            gradient: stops, sidebarOpacity: opacity, hover: hover, selected: selected, text: text,
            secondaryText: secondary, icon: ink.withAlpha(0.7), accent: accent(from: colors[0], on: surfaces, dark: dark),
            isDark: dark, grain: theme.grain)
    }

    /// Moves `color` toward `tone` until label text reads on it, and on a
    /// selected row over it (as composited over the material).
    nonisolated static func readable(_ color: RGBAColor, dark: Bool, opacity: Double, selected: RGBAColor) -> RGBAColor {
        let material = dark ? darkMaterial : lightMaterial
        let tone = dark ? darkTone : RGBAColor.white
        let label = (dark ? RGBAColor.white : .black).withAlpha(labelAlpha)
        func reads(_ surface: RGBAColor) -> Bool { label.over(surface).contrast(with: surface) >= textContrast }
        var color = color
        for _ in 0..<40 {
            let surface = color.withAlpha(opacity).over(material)
            if reads(surface), reads(selected.over(surface)) { break }
            color = color.mixed(with: tone, 0.08)
        }
        return color
    }

    /// The theme's first colour, deepened or lightened until it stands out (3:1) on every surface.
    nonisolated static func accent(from color: RGBAColor, on surfaces: [RGBAColor], dark: Bool) -> RGBAColor {
        let hsb = color.hsb
        var accent = RGBAColor(hue: hsb.hue, saturation: max(hsb.saturation, 0.55), brightness: dark ? 0.95 : 0.6)
        let target = dark ? RGBAColor.white : RGBAColor.black
        for _ in 0..<40 where surfaces.contains(where: { accent.contrast(with: $0) < accentContrast }) {
            accent = accent.mixed(with: target, 0.08)
        }
        return accent
    }
}
