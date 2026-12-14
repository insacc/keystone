import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import Foundation
import Testing
@testable import Theming

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(ThemingFeature())
    #expect(registry.installedFeatureIDs == [ThemingFeature.id])
    #expect(registry.spaceThemeEditor != nil, "the space sheet gets the picker")
}

/// Every theme we can make, in both appearances: label text passes WCAG AA
/// (4.5:1) on every gradient stop and on a selected row, secondary text too,
/// and the accent stands out (3:1).
@Test func derivedPalettesKeepTextReadable() {
    var themes = SpaceTheme.presets.map(\.theme)
    for x in stride(from: 0.0, through: 1.0, by: 0.125) {
        for y in stride(from: 0.0, through: 1.0, by: 0.25) {
            themes.append(SpaceTheme(dots: [SpaceTheme.Dot(x: x, y: y), SpaceTheme.Dot(x: 1 - x, y: 1 - y)]))
        }
    }
    themes.append(SpaceTheme(seedHex: "#EAB308"))  // yellow, the hardest for white text
    themes.append(SpaceTheme(seedHex: "#6B7280"))

    var checked = 0
    for base in themes {
        for intensity in [0.0, 0.3, 0.6, 1.0] {
            for appearance in SpaceTheme.Appearance.allCases {
                for systemIsDark in [false, true] {
                    var theme = base
                    theme.intensity = intensity
                    theme.appearance = appearance
                    let palette = ThemeDerivation.palette(for: theme, systemIsDark: systemIsDark)
                    let material = palette.isDark ? ThemeDerivation.darkMaterial : ThemeDerivation.lightMaterial
                    for stop in palette.gradient {
                        let surface = stop.withAlpha(palette.sidebarOpacity).over(material)
                        let selectedRow = palette.selected.over(surface)
                        for background in [surface, selectedRow] {
                            #expect(palette.text.over(background).contrast(with: background) >= 4.5)
                            #expect(palette.secondaryText.over(background).contrast(with: background) >= 4.5)
                        }
                        #expect(palette.accent.contrast(with: surface) >= 3)
                    }
                    checked += 1
                }
            }
        }
    }
    #expect(checked > 300)
}

@Test func themesFollowTheirSettings() throws {
    let ocean = SpaceTheme.presets[0].theme
    let light = ThemeDerivation.palette(for: ocean, systemIsDark: false)
    let dark = ThemeDerivation.palette(for: ocean, systemIsDark: true)
    #expect(!light.isDark)
    #expect(dark.isDark, "auto follows the system")
    #expect(light.gradient.count == 2)

    var forcedLight = ocean
    forcedLight.appearance = .light
    #expect(!ThemeDerivation.palette(for: forcedLight, systemIsDark: true).isDark)

    var subtle = ocean
    subtle.intensity = 0
    var vivid = ocean
    vivid.intensity = 1
    let subtlePalette = ThemeDerivation.palette(for: subtle, systemIsDark: false)
    let vividPalette = ThemeDerivation.palette(for: vivid, systemIsDark: false)
    #expect(subtlePalette.sidebarOpacity < 0.5, "low intensity lets the sidebar material through")
    #expect(vividPalette.sidebarOpacity == 1)
    #expect(vividPalette.gradient[0].hsb.saturation > subtlePalette.gradient[0].hsb.saturation)

    // Distinct spaces look distinct.
    let sunset = ThemeDerivation.palette(for: SpaceTheme.presets[1].theme, systemIsDark: false)
    #expect(sunset.gradient[0].hex != light.gradient[0].hex)

    // JSON round trip, clamping and the colour field.
    let theme = SpaceTheme(dots: [SpaceTheme.Dot(x: 1.5, y: -1)] + Array(repeating: SpaceTheme.Dot(x: 0, y: 0), count: 4),
                           intensity: 2, appearance: .dark, grain: 0.3)
    #expect(theme.dots.count == 3)
    #expect(theme.dots[0] == SpaceTheme.Dot(x: 1, y: 0))
    #expect(theme.intensity == 1)
    #expect(SpaceTheme.decode(theme.json) == theme)
    #expect(SpaceTheme.decode(JSONText(rawValue: "nope")) == nil)
    #expect(ColorField.color(x: 0.6, y: 0).hsb.saturation < ColorField.color(x: 0.6, y: 1).hsb.saturation)
    #expect(ColorField.color(x: 0.6, y: 0).luminance > ColorField.color(x: 0.6, y: 1).luminance)
    #expect(ThemeDerivation.palette(for: theme, systemIsDark: false).grain == 0.3)
}

/// Arc gives every space a colour. A space with no theme and no stored colour still
/// gets a default gradient, and sibling spaces get different ones.
@MainActor
@Test func spacesWithoutAColourGetADefaultGradient() async throws {
    let store = try BrowserStore.inMemory()
    let tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-default"))
    await tabs.start()
    let home = try #require(tabs.activeSpace)
    let work = try await store.createSpace(name: "Work", icon: nil, profileID: home.profileID, placement: .bottom)
    let controller = ThemeController(tabs: tabs)
    controller.systemIsDark = { false }
    controller.start()
    await controller.loadColors()
    for _ in 0..<100 where tabs.spaces.count < 2 { try await Task.sleep(for: .milliseconds(10)) }

    #expect(controller.palette(for: home) != nil)
    let workSpace = try #require(tabs.spaces.first { $0.id == work.id })
    let homeTheme = try #require(controller.theme(for: home))
    let workTheme = try #require(controller.theme(for: workSpace))
    #expect(homeTheme.dots != workTheme.dots, "sibling spaces get different default seeds")
    controller.stop()
    tabs.stop()
    Palette.apply(.system, themed: false, animated: false)
}

@MainActor
@Test func paletteFollowsTheActiveSpaceAndSwipes() async throws {
    let store = try BrowserStore.inMemory()
    let tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-theme"))
    await tabs.start()
    let home = try #require(tabs.activeSpace)
    let work = try await store.createSpace(name: "Work", icon: nil, profileID: home.profileID, placement: .bottom)
    let sunset = SpaceTheme.presets[1].theme
    try await store.updateSpace(work.id) { $0.theme = sunset.json }
    try await store.setSetting(ThemeController.spaceColorsKey, to: [home.id.rawValue: "#22C55E"])

    let controller = ThemeController(tabs: tabs)
    controller.systemIsDark = { false }
    controller.start()
    await controller.loadColors()
    for _ in 0..<100 where tabs.spaces.count < 2 { try await Task.sleep(for: .milliseconds(10)) }

    // Home has only a colour: a subtle theme from it.
    let homePalette = try #require(controller.palette(for: tabs.activeSpace))
    #expect(Palette.isThemed)
    #expect(Palette.current == homePalette)
    let workPalette = try #require(controller.palette(for: tabs.spaces.first { $0.id == work.id }))
    #expect(Palette.spaceAccents[work.id.rawValue] == workPalette.accent)

    // Half-way through a swipe: half-way between the palettes.
    controller.follow(SpaceTransition(source: home.id, destination: work.id, fraction: 0.5))
    #expect(Palette.current == homePalette.blended(with: workPalette, 0.5))

    await tabs.switchToSpace(work.id)
    for _ in 0..<100 where Palette.current != workPalette { try await Task.sleep(for: .milliseconds(10)) }
    #expect(Palette.current == workPalette)
    controller.stop()
    tabs.stop()
    Palette.apply(.system, themed: false, animated: false)
}
