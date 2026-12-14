import BrowserCore
import DesignSystem
import Foundation

/// A space's theme, stored as JSON in `Space.theme`.
struct SpaceTheme: Codable, Equatable, Sendable {
    /// A colour as a point on the picker's 2D field: x is the hue (0...1),
    /// y runs from light and soft (0, top) to deep and saturated (1, bottom).
    struct Dot: Codable, Equatable, Sendable, Hashable {
        var x: Double
        var y: Double

        init(x: Double, y: Double) {
            self.x = min(max(x, 0), 1)
            self.y = min(max(y, 0), 1)
        }

        var color: RGBAColor { ColorField.color(x: x, y: y) }
    }

    enum Appearance: String, Codable, Sendable, CaseIterable {
        case auto, light, dark
    }

    static let maxDots = 3

    /// One to three colours: one is a solid colour, more make a gradient.
    var dots: [Dot]
    /// How strongly the colour covers the chrome (0 subtle and translucent ... 1 vivid).
    var intensity: Double
    var appearance: Appearance
    /// Film grain over the sidebar (0 off ... 1).
    var grain: Double

    init(dots: [Dot], intensity: Double = 0.6, appearance: Appearance = .auto, grain: Double = 0) {
        self.dots = Array(dots.prefix(Self.maxDots))
        self.intensity = min(max(intensity, 0), 1)
        self.appearance = appearance
        self.grain = min(max(grain, 0), 1)
    }

    /// An Arc-like theme from a space's plain colour (spaces without a theme yet):
    /// two tones of the hue — lighter at one end, deeper at the other — for a vivid
    /// diagonal gradient, not a flat near-grey wash.
    init(seedHex: String) {
        let hsb = (RGBAColor(hex: seedHex) ?? .white).hsb
        if hsb.saturation < 0.08 {
            self.init(dots: [Dot(x: 0.6, y: 0.05)], intensity: 0.35)
        } else {
            self.init(dots: [Dot(x: hsb.hue, y: 0.4), Dot(x: hsb.hue, y: 0.72)], intensity: 0.55)
        }
    }

    // MARK: JSON

    static func decode(_ text: JSONText?) -> SpaceTheme? {
        guard let data = text?.rawValue.data(using: .utf8),
              let theme = try? JSONDecoder().decode(SpaceTheme.self, from: data), !theme.dots.isEmpty else { return nil }
        return theme
    }

    var json: JSONText? { try? JSONText(self) }

    // MARK: Presets

    static let presets: [(name: String, theme: SpaceTheme)] = [
        ("Ocean", SpaceTheme(dots: [Dot(x: 0.58, y: 0.55), Dot(x: 0.5, y: 0.35)])),
        ("Sunset", SpaceTheme(dots: [Dot(x: 0.02, y: 0.6), Dot(x: 0.08, y: 0.45), Dot(x: 0.92, y: 0.5)])),
        ("Forest", SpaceTheme(dots: [Dot(x: 0.36, y: 0.7), Dot(x: 0.28, y: 0.45)])),
        ("Lavender", SpaceTheme(dots: [Dot(x: 0.75, y: 0.3)], intensity: 0.5)),
        ("Peach", SpaceTheme(dots: [Dot(x: 0.06, y: 0.25)], intensity: 0.55)),
        ("Mint", SpaceTheme(dots: [Dot(x: 0.44, y: 0.25)], intensity: 0.5)),
        ("Midnight", SpaceTheme(dots: [Dot(x: 0.66, y: 0.9), Dot(x: 0.75, y: 0.8)], appearance: .dark, grain: 0.4)),
        ("Graphite", SpaceTheme(dots: [Dot(x: 0.6, y: 0.0)], intensity: 0.3)),
    ]
}

/// The picker's colour field: hue across, light-to-deep down.
enum ColorField {
    nonisolated static func color(x: Double, y: Double) -> RGBAColor {
        let depth = min(max(y, 0), 1)
        return RGBAColor(hue: min(max(x, 0), 0.999), saturation: 0.08 + 0.72 * depth, brightness: 1 - 0.42 * depth)
    }
}
