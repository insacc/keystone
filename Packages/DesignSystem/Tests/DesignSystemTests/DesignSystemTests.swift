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

/// One wash ladder for every control: none < hover < active < pressed.
@Test func washDeepensFromHoverToPress() {
    let none = Interaction.washOpacity(hovered: false, pressed: false)
    let hover = Interaction.washOpacity(hovered: true, pressed: false)
    let active = Interaction.washOpacity(hovered: false, pressed: false, active: true)
    let pressed = Interaction.washOpacity(hovered: true, pressed: true)
    #expect(none == 0)
    #expect(none < hover && hover < active && active < pressed)
    // Disabled controls ignore the pointer but keep an active wash.
    #expect(Interaction.washOpacity(hovered: true, pressed: true, enabled: false) == 0)
    #expect(Interaction.washOpacity(hovered: true, pressed: false, active: true, enabled: false) == active)
}

/// Tiles are always visible, and brighten from rest to hover to active.
@Test func tilesAreVisibleAtRestAndBrightenOnHoverAndActive() {
    for dark in [false, true] {
        let rest = TileSurface.opacity(hovered: false, active: false, dark: dark)
        let hover = TileSurface.opacity(hovered: true, active: false, dark: dark)
        let active = TileSurface.opacity(hovered: false, active: true, dark: dark)
        #expect(rest > 0)
        #expect(rest < hover && hover < active)
    }
}

/// The AppKit button follows the same ladder as the SwiftUI style.
@MainActor
@Test func appKitChromeButtonSharesTheWash() {
    let button = ChromeButton(symbol: "xmark", label: "Close")
    #expect(button.toolTip == "Close")
    #expect(button.accessibilityLabel() == "Close")
    #expect(button.image != nil)
    #expect(button.washOpacity == 0)
    button.setHovered(true)
    #expect(button.washOpacity == Interaction.hoverOpacity)
    button.isActive = true
    #expect(button.washOpacity == Interaction.activeOpacity)
    button.isEnabled = false
    button.isActive = false
    #expect(button.washOpacity == 0)
}

/// Scrolled out from under the pointer, a button gets no exit event: rebuilding its area clears the hover.
@MainActor
@Test func rebuiltTrackingAreaClearsAStaleHover() {
    let button = ChromeButton(symbol: "xmark", label: "Close")
    button.setHovered(true)
    button.updateTrackingAreas()
    #expect(!button.isHovered)
    #expect(button.washOpacity == 0)
}

@Test func iconLinksAreFoundInPageHTML() throws {
    let base = try #require(URL(string: "https://app.example.com/home/"))
    let html = """
    <html><head>
    <link rel="mask-icon" href="/mask.svg" color="#000">
    <LINK REL='apple-touch-icon' HREF='/touch.png'>
    <link data-rel="icon" rel=stylesheet href="/style.css">
    <link rel="icon" type="image/svg+xml" href="/icon.svg">
    <link href="data:image/png;base64,AAAA" rel="icon">
    <link rel="shortcut icon" href="static/fav.png?v=1&amp;s=2">
    </head></html>
    """
    #expect(FaviconCache.iconURL(inHTML: html, base: base)?.absoluteString
        == "https://app.example.com/home/static/fav.png?v=1&s=2")
    let touchOnly = "<link rel=apple-touch-icon-precomposed href=//cdn.example.com/t.png><link rel=icon href=/i.svg>"
    #expect(FaviconCache.iconURL(inHTML: touchOnly, base: base)?.absoluteString == "https://cdn.example.com/t.png")
    #expect(FaviconCache.iconURL(inHTML: "<link rel=\"icon\" href=\"/i.svg\">", base: base)?.absoluteString
        == "https://app.example.com/i.svg")
    #expect(FaviconCache.iconURL(inHTML: "<link rel=\"mask-icon\" href=\"/m.svg\">", base: base) == nil)
    #expect(FaviconCache.iconURL(inHTML: "<link rel=\"icon\" href=\"javascript:x\">", base: base) == nil)
    #expect(FaviconCache.fallbackURL(forPage: "https://www.youtube.com/watch?v=1") == "https://www.youtube.com/favicon.ico")
    #expect(FaviconCache.fallbackURL(forPage: "about:blank") == nil)
}

/// Hands out scripted events; nil, as when the deadline passes, once they run out.
/// Pumping the real event queue instead ends the `swift test` process early.
private final class ScriptedWindow: NSWindow {
    var events: [NSEvent] = []

    override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode,
                            dequeue: Bool) -> NSEvent? {
        events.isEmpty ? nil : events.removeFirst()
    }
}

/// Presses a holdable button in a window that is never shown and reports what it did.
@MainActor
private final class PressRecorder: NSObject {
    private(set) var clicks = 0
    private(set) var holds = 0
    private let button = ChromeButton(symbol: "chevron.left", label: "Back", size: 26)
    private let window = ScriptedWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                                        styleMask: [.borderless], backing: .buffered, defer: false)
    static let inside = NSPoint(x: 10, y: 10)
    static let outside = NSPoint(x: 150, y: 150)

    override init() {
        super.init()
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(button)
        button.target = self
        button.action = #selector(click)
        button.onHold = { [weak self] in self?.holds += 1 }
    }

    @objc private func click() { clicks += 1 }

    func press(then events: [(NSEvent.EventType, NSPoint)], enabled: Bool = true) throws {
        button.isEnabled = enabled
        window.events = try events.map { try event($0.0, at: $0.1) }
        button.mouseDown(with: try event(.leftMouseDown, at: Self.inside))
        #expect(!button.isPressed)
    }

    private func event(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
}

@MainActor
@Test func holdableButtonTellsClicksHoldsAndCancelledPressesApart() throws {
    let click = PressRecorder()
    try click.press(then: [(.leftMouseUp, PressRecorder.inside)])
    #expect(click.clicks == 1 && click.holds == 0)

    let hold = PressRecorder()
    try hold.press(then: [])
    #expect(hold.clicks == 0 && hold.holds == 1)

    let draggedOff = PressRecorder()
    try draggedOff.press(then: [(.leftMouseDragged, PressRecorder.outside), (.leftMouseUp, PressRecorder.outside)])
    #expect(draggedOff.clicks == 0 && draggedOff.holds == 0)

    let returned = PressRecorder()
    try returned.press(then: [
        (.leftMouseDragged, PressRecorder.outside),
        (.leftMouseDragged, PressRecorder.inside),
        (.leftMouseUp, PressRecorder.inside),
    ])
    #expect(returned.clicks == 1 && returned.holds == 0)

    let disabled = PressRecorder()
    try disabled.press(then: [], enabled: false)
    #expect(disabled.clicks == 0 && disabled.holds == 0)
}
