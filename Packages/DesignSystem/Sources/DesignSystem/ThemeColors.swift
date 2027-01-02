import AppKit

/// An sRGB colour with plain components: Sendable, comparable, and easy to mix.
public struct RGBAColor: Codable, Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// "#RRGGBB" (or "RRGGBB").
    public init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    public static let white = RGBAColor(red: 1, green: 1, blue: 1)
    public static let black = RGBAColor(red: 0, green: 0, blue: 0)

    public var hex: String {
        let parts = [red, green, blue].map { Int(($0.clamped * 255).rounded()) }
        return String(format: "#%02X%02X%02X", parts[0], parts[1], parts[2])
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    public var cgColor: CGColor { nsColor.cgColor }

    public func withAlpha(_ alpha: Double) -> RGBAColor {
        RGBAColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    /// Linear interpolation (components and alpha): 0 is self, 1 is `other`.
    public func mixed(with other: RGBAColor, _ amount: Double) -> RGBAColor {
        let amount = amount.clamped
        func lerp(_ start: Double, _ end: Double) -> Double { start + (end - start) * amount }
        return RGBAColor(red: lerp(red, other.red), green: lerp(green, other.green), blue: lerp(blue, other.blue),
                         alpha: lerp(alpha, other.alpha))
    }

    /// WCAG relative luminance (alpha ignored).
    public var luminance: Double {
        func channel(_ value: Double) -> Double {
            value <= 0.039_28 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red.clamped) + 0.7152 * channel(green.clamped) + 0.0722 * channel(blue.clamped)
    }

    /// WCAG contrast ratio between two opaque colours (1...21).
    public func contrast(with other: RGBAColor) -> Double {
        let lighter = max(luminance, other.luminance)
        let darker = min(luminance, other.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// This colour drawn over `background` (alpha compositing).
    public func over(_ background: RGBAColor) -> RGBAColor {
        background.mixed(with: withAlpha(background.alpha), alpha)
    }

    /// Hue, saturation and brightness (each 0...1).
    public var hsb: HSB {
        let color = nsColor
        return HSB(hue: Double(color.hueComponent), saturation: Double(color.saturationComponent),
                   brightness: Double(color.brightnessComponent))
    }

    public struct HSB: Equatable, Sendable {
        public var hue: Double
        public var saturation: Double
        public var brightness: Double
    }

    public init(hue: Double, saturation: Double, brightness: Double, alpha: Double = 1) {
        let color = NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: alpha)
            .usingColorSpace(.sRGB) ?? .gray
        self.init(red: Double(color.redComponent), green: Double(color.greenComponent),
                  blue: Double(color.blueComponent), alpha: Double(color.alphaComponent))
    }
}

private extension Double {
    var clamped: Double { Swift.min(Swift.max(self, 0), 1) }
}

/// Every colour the chrome draws with, derived from the active space's theme.
public struct ThemePalette: Equatable, Sendable {
    /// Window background (around the page) and the sidebar's base: 1-3 stops, top to bottom.
    public var gradient: [RGBAColor]
    /// How much of the gradient covers the sidebar's translucent material (0...1).
    public var sidebarOpacity: Double
    public var hover: RGBAColor
    public var selected: RGBAColor
    public var text: RGBAColor
    public var secondaryText: RGBAColor
    public var icon: RGBAColor
    public var accent: RGBAColor
    /// Dark chrome (white text) or light chrome (black text).
    public var isDark: Bool
    /// Film grain strength (0 off ... 1).
    public var grain: Double

    public init(gradient: [RGBAColor], sidebarOpacity: Double, hover: RGBAColor, selected: RGBAColor, text: RGBAColor,
                secondaryText: RGBAColor, icon: RGBAColor, accent: RGBAColor, isDark: Bool, grain: Double) {
        self.gradient = gradient
        self.sidebarOpacity = sidebarOpacity
        self.hover = hover
        self.selected = selected
        self.text = text
        self.secondaryText = secondaryText
        self.icon = icon
        self.accent = accent
        self.isDark = isDark
        self.grain = grain
    }

    /// No theme: system materials and colours.
    public static let system = ThemePalette(
        gradient: [RGBAColor(red: 0.93, green: 0.93, blue: 0.94)], sidebarOpacity: 0,
        hover: RGBAColor.black.withAlpha(0.06), selected: RGBAColor.white.withAlpha(0.7),
        text: RGBAColor(red: 0.1, green: 0.1, blue: 0.1), secondaryText: RGBAColor(red: 0.4, green: 0.4, blue: 0.42),
        icon: RGBAColor(red: 0.3, green: 0.3, blue: 0.32), accent: RGBAColor(hex: "#3B82F6") ?? .black,
        isDark: false, grain: 0)

    /// Incognito windows: near black, whatever the space's theme or the system appearance.
    public static let incognito = ThemePalette(
        gradient: [RGBAColor(hex: "#2E2E36") ?? .black, RGBAColor(hex: "#1C1C22") ?? .black], sidebarOpacity: 0.95,
        hover: RGBAColor.white.withAlpha(0.08), selected: RGBAColor.white.withAlpha(0.16),
        text: .white, secondaryText: RGBAColor(red: 0.72, green: 0.72, blue: 0.76),
        icon: RGBAColor(red: 0.8, green: 0.8, blue: 0.84), accent: RGBAColor(hex: "#A9A9C2") ?? .white,
        isDark: true, grain: 0)

    /// The colour of the background at the middle of the gradient.
    public var base: RGBAColor { gradient.isEmpty ? .white : gradient[gradient.count / 2] }

    /// Between two palettes (space switches, swipes). Lists of stops are
    /// matched by position, padding the shorter with its last stop.
    public func blended(with other: ThemePalette, _ amount: Double) -> ThemePalette {
        let count = max(gradient.count, other.gradient.count, 1)
        func stop(_ list: [RGBAColor], _ index: Int) -> RGBAColor { list.isEmpty ? .white : list[min(index, list.count - 1)] }
        return ThemePalette(
            gradient: (0..<count).map { stop(gradient, $0).mixed(with: stop(other.gradient, $0), amount) },
            sidebarOpacity: sidebarOpacity + (other.sidebarOpacity - sidebarOpacity) * amount,
            hover: hover.mixed(with: other.hover, amount), selected: selected.mixed(with: other.selected, amount),
            text: text.mixed(with: other.text, amount),
            secondaryText: secondaryText.mixed(with: other.secondaryText, amount),
            icon: icon.mixed(with: other.icon, amount), accent: accent.mixed(with: other.accent, amount),
            isDark: amount < 0.5 ? isDark : other.isDark,
            grain: grain + (other.grain - grain) * amount)
    }
}
