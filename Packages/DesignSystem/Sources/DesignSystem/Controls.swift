import AppKit
import SwiftUI

/// One interaction language for every control in the chrome: the same hover wash,
/// press state, corner radii and timing, whether a control is SwiftUI or AppKit.
/// Build controls from the pieces below instead of styling a button by hand.
public enum Interaction {
    /// Wash behind a hovered control: the label colour at this opacity.
    public static let hoverOpacity = 0.08
    /// Wash while the pointer is down: deeper than hover.
    public static let pressOpacity = 0.16
    /// Wash behind a control that is on or current (the active tile, a chosen icon).
    public static let activeOpacity = 0.14
    /// Pressed controls shrink a touch.
    public static let pressScale: CGFloat = 0.94
    /// Corner radius of icon buttons.
    public static let cornerRadius: CGFloat = 6
    /// Corner radius of rows and tiles.
    public static let rowCornerRadius: CGFloat = 8
    /// Every hover and press transition takes this long.
    public static let duration: TimeInterval = 0.12
    /// How long a press must last to count as a hold.
    public static let holdDelay: TimeInterval = 0.35
    /// The SwiftUI animation for hover and press.
    public static var animation: Animation { .easeOut(duration: duration) }

    /// The wash opacity for a control's state. A disabled control shows only its
    /// active wash: it does not react to the pointer.
    public static func washOpacity(hovered: Bool, pressed: Bool, active: Bool = false,
                                   enabled: Bool = true) -> Double {
        guard enabled else { return active ? activeOpacity : 0 }
        if pressed { return pressOpacity }
        if active { return activeOpacity }
        return hovered ? hoverOpacity : 0
    }

    /// Runs AppKit changes (`animator()` values, layout) with the shared timing.
    @MainActor
    public static func animate(_ changes: () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            changes()
        }
    }
}

// MARK: - SwiftUI

/// The chrome's button style: no bezel; the shared wash on hover, deeper and a
/// touch smaller while pressed. `isActive` keeps the wash on (a current item).
public struct ChromeButtonStyle: ButtonStyle {
    public var isActive: Bool
    public var cornerRadius: CGFloat

    public init(isActive: Bool = false, cornerRadius: CGFloat = Interaction.cornerRadius) {
        self.isActive = isActive
        self.cornerRadius = cornerRadius
    }

    public func makeBody(configuration: Configuration) -> some View {
        ChromeButtonBody(configuration: configuration, isActive: isActive, cornerRadius: cornerRadius)
    }
}

private struct ChromeButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isActive: Bool
    let cornerRadius: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            .background(RoundedRectangle(cornerRadius: cornerRadius).fill(Color.primary.opacity(
                Interaction.washOpacity(hovered: hovered, pressed: pressed, active: isActive, enabled: isEnabled))))
            .scaleEffect(pressed ? Interaction.pressScale : 1)
            .animation(Interaction.animation, value: hovered)
            .animation(Interaction.animation, value: pressed)
            .animation(Interaction.animation, value: isActive)
            .onHover { hovered = $0 }
    }
}

public extension ButtonStyle where Self == ChromeButtonStyle {
    /// The chrome's button style (see `ChromeButtonStyle`).
    static var chrome: ChromeButtonStyle { ChromeButtonStyle() }
    /// The chrome's button style, washed while `active`.
    static func chrome(active: Bool) -> ChromeButtonStyle { ChromeButtonStyle(isActive: active) }
}

/// The standard icon button: an SF Symbol in a fixed hit box, with a tooltip,
/// a VoiceOver label and the chrome's hover and press.
public struct ChromeIconButton: View {
    public static let defaultSize = CGSize(width: 26, height: 24)

    let symbol: String
    let label: String
    let size: CGSize
    let pointSize: CGFloat
    let isActive: Bool
    let action: () -> Void

    public init(_ symbol: String, label: String, size: CGSize = ChromeIconButton.defaultSize,
                pointSize: CGFloat = 13, isActive: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.size = size
        self.pointSize = pointSize
        self.isActive = isActive
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: pointSize, weight: .medium))
                .frame(width: size.width, height: size.height)
        }
        .buttonStyle(ChromeButtonStyle(isActive: isActive))
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The chrome's hover wash for things that are not Buttons (tiles, menus, rows).
public struct ChromeHover: ViewModifier {
    var isActive: Bool
    var cornerRadius: CGFloat
    @State private var hovered = false

    public func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius).fill(Color.primary.opacity(
                Interaction.washOpacity(hovered: hovered, pressed: false, active: isActive))))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            .animation(Interaction.animation, value: hovered)
            .animation(Interaction.animation, value: isActive)
            .onHover { hovered = $0 }
    }
}

/// Arc's tile surface (Favorites): a translucent white card that is always there,
/// lighter on hover and brightest when active, like the sidebar's active row.
public enum TileSurface {
    /// The card's white opacity for a state, in light or dark mode.
    public static func opacity(hovered: Bool, active: Bool, dark: Bool) -> Double {
        if active { return dark ? 0.2 : 0.9 }
        if hovered { return dark ? 0.14 : 0.65 }
        return dark ? 0.08 : 0.45
    }
}

/// The tile surface as a modifier, with the shared timing.
public struct ChromeTile: ViewModifier {
    var isActive: Bool
    var cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    public func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color.white.opacity(TileSurface.opacity(hovered: hovered, active: isActive, dark: dark)))
                .shadow(color: .black.opacity(isActive && !dark ? 0.12 : 0), radius: 1.5, y: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            .animation(Interaction.animation, value: hovered)
            .animation(Interaction.animation, value: isActive)
            .onHover { hovered = $0 }
    }
}

public extension View {
    /// Puts the view on the tile surface (see `TileSurface`).
    func chromeTile(isActive: Bool = false, cornerRadius: CGFloat = Interaction.rowCornerRadius) -> some View {
        modifier(ChromeTile(isActive: isActive, cornerRadius: cornerRadius))
    }

    /// Adds the chrome's hover wash (and an active wash while `isActive`).
    func chromeHover(isActive: Bool = false, cornerRadius: CGFloat = Interaction.cornerRadius) -> some View {
        modifier(ChromeHover(isActive: isActive, cornerRadius: cornerRadius))
    }
}

// MARK: - AppKit

/// The wash as a layer, for AppKit views: fades between the shared opacities
/// with the shared timing. Add `layer` under the view's content and keep its frame.
@MainActor
public final class InteractionWash {
    public let layer = CALayer()

    public init(cornerRadius: CGFloat = Interaction.cornerRadius) {
        layer.cornerRadius = cornerRadius
    }

    /// Shows `opacity` of the label colour as it resolves in `appearance`.
    public func set(opacity: Double, appearance: NSAppearance, animated: Bool = true) {
        var color = NSColor.clear.cgColor
        appearance.performAsCurrentDrawingAppearance {
            color = NSColor.labelColor.withAlphaComponent(opacity).cgColor
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? Interaction.duration : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        CATransaction.setDisableActions(!animated)
        layer.backgroundColor = color
        CATransaction.commit()
    }
}

/// AppKit icon button with the chrome's hover wash and press state.
@MainActor
public final class ChromeButton: NSButton {
    public var symbol: String {
        didSet { updateImage() }
    }
    /// Keeps the wash on, like `ChromeButtonStyle(isActive:)`.
    public var isActive = false {
        didSet { updateWash() }
    }
    override public var isEnabled: Bool {
        didSet { updateWash() }
    }
    /// Runs when the button is held for `Interaction.holdDelay`, while the mouse is
    /// still down. That press does not send `action`. Nil: an ordinary button.
    public var onHold: (() -> Void)?
    private enum PressOutcome { case click, hold, cancel }
    private let pointSize: CGFloat
    private let wash = InteractionWash()
    private(set) var isHovered = false
    private(set) var isPressed = false

    public init(symbol: String, label: String, size: CGFloat = 20, pointSize: CGFloat = 11) {
        self.symbol = symbol
        self.pointSize = pointSize
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        isBordered = false
        imagePosition = .imageOnly
        setButtonType(.momentaryChange)
        toolTip = label
        setAccessibilityLabel(label)
        contentTintColor = .secondaryLabelColor
        wantsLayer = true
        layer?.addSublayer(wash.layer)
        updateImage()
        // Its size is intrinsic, so it works in stack views and frame layout alike.
        self.size = size
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    private var size: CGFloat = 20
    override public var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }
    /// NSButton insets its alignment rect, which would make the frame, and the wash
    /// that fills it, taller than the size the button is laid out at.
    override public var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The wash's current opacity (tests).
    var washOpacity: Double {
        Interaction.washOpacity(hovered: isHovered, pressed: isPressed, active: isActive, enabled: isEnabled)
    }

    override public func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.layer.frame = bounds
        CATransaction.commit()
    }

    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
        // A rebuilt area sends no exit if the pointer has already left (scrolling).
        if isHovered, !containsPointer { setHovered(false) }
    }

    private var containsPointer: Bool {
        guard let window else { return false }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override public func mouseEntered(with event: NSEvent) { setHovered(true) }
    override public func mouseExited(with event: NSEvent) { setHovered(false) }

    func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        updateWash()
    }

    /// NSButton tracks the click inside `super.mouseDown`; the wash deepens meanwhile.
    /// A button with `onHold` tracks the press itself, to tell a hold from a click.
    override public func mouseDown(with event: NSEvent) {
        isPressed = true
        updateWash()
        defer {
            isPressed = false
            updateWash()
        }
        guard isEnabled, let onHold else {
            super.mouseDown(with: event)
            return
        }
        switch trackPress() {
        case .click: sendAction(action, to: target)
        case .hold: onHold()
        case .cancel: break
        }
    }

    /// Follows the pressed mouse until it is released or has been held long enough.
    private func trackPress() -> PressOutcome {
        var deadline = Date(timeIntervalSinceNow: Interaction.holdDelay)
        var isInside = true
        while let window {
            guard let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: deadline,
                                               inMode: .eventTracking, dequeue: true) else {
                if isInside { return .hold }
                deadline = .distantFuture  // dragged off: only the release matters now
                continue
            }
            isInside = bounds.contains(convert(event.locationInWindow, from: nil))
            if event.type == .leftMouseUp { return isInside ? .click : .cancel }
            if isPressed != isInside {
                isPressed = isInside
                updateWash()
            }
        }
        return .cancel
    }

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateWash(animated: false)
    }

    private func updateImage() {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?.withSymbolConfiguration(config)
    }

    private func updateWash(animated: Bool = true) {
        wash.set(opacity: washOpacity, appearance: effectiveAppearance, animated: animated)
    }
}
