import AppKit
@testable import DesignSystem
import Testing

@Test func colourMathFollowsWCAG() throws {
    let blue = try #require(RGBAColor(hex: "#3B82F6"))
    #expect(blue.hex == "#3B82F6")
    #expect(RGBAColor.white.contrast(with: .black) > 20.9)
    #expect(abs(RGBAColor.white.luminance - 1) < 0.0001)
    #expect(RGBAColor.black.mixed(with: .white, 0.5).hex == "#808080")
    #expect(RGBAColor.white.withAlpha(0.5).over(.black).hex == "#808080")
    let hsb = RGBAColor(hue: 0.6, saturation: 0.5, brightness: 0.8).hsb
    #expect(abs(hsb.hue - 0.6) < 0.01)
    #expect(abs(hsb.brightness - 0.8) < 0.01)
}

@MainActor
@Test func palettesBlendAndNotify() {
    let dark = ThemePalette(gradient: [.black, .black], sidebarOpacity: 1, hover: .white, selected: .white, text: .white,
                            secondaryText: .white, icon: .white, accent: .white, isDark: true, grain: 0)
    let halfway = ThemePalette.system.blended(with: dark, 0.5)
    #expect(halfway.gradient.count == 2)
    #expect(halfway.sidebarOpacity == 0.5)
    #expect(!ThemePalette.system.blended(with: dark, 0.4).isDark)
    #expect(ThemePalette.system.blended(with: dark, 0.6).isDark)
    #expect(ThemePalette.system.blended(with: dark, 1) == dark)

    final class Counter: @unchecked Sendable { var value = 0 }
    let notified = Counter()
    let observer = NotificationCenter.default.addObserver(forName: Palette.didChange, object: nil, queue: nil) { _ in
        notified.value += 1
    }
    Palette.apply(dark, animated: true)
    Palette.apply(dark, animated: true)  // unchanged: no second notification
    #expect(Palette.current == dark)
    #expect(Palette.isThemed)
    Palette.apply(.system, themed: false, animated: false)
    #expect(Palette.accent == .controlAccentColor)
    #expect(notified.value == 2)
    NotificationCenter.default.removeObserver(observer)
}

@Test func sidebarIsTwoHundredFortyPointsWide() {
    #expect(Metrics.sidebarWidth == 240)
}

@Test func defaultWindowFitsMinimum() {
    #expect(Metrics.defaultWindowSize.width >= Metrics.minimumWindowSize.width)
    #expect(Metrics.defaultWindowSize.height >= Metrics.minimumWindowSize.height)
}
