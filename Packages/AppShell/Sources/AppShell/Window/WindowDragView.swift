import AppKit
import SwiftUI

/// What double-clicking a window's title bar does, from System Settings › Desktop & Dock.
public enum TitleBarDoubleClickAction: Equatable, Sendable {
    case zoom
    case minimize
    case none

    /// Maps the system preference. `AppleActionOnDoubleClick` is "Maximize", "Fill",
    /// "Minimize" or "None"; older systems only set `AppleMiniaturizeOnDoubleClick`.
    /// Unset means Zoom, macOS's default. "Fill" has no public API, so it zooms too.
    public static func from(preference: String?, legacyMinimize: Bool) -> Self {
        switch preference {
        case "Minimize": .minimize
        case "None": .none
        case "Maximize", "Fill": .zoom
        default: legacyMinimize ? .minimize : .zoom
        }
    }

    /// The user's current choice.
    public static var current: Self {
        let defaults = UserDefaults.standard
        return from(preference: defaults.string(forKey: "AppleActionOnDoubleClick"),
                    legacyMinimize: defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"))
    }
}

public extension NSWindow {
    /// Does what double-clicking a real title bar would.
    func performTitleBarDoubleClick(_ action: TitleBarDoubleClickAction = .current) {
        switch action {
        case .zoom: zoom(nil)
        case .minimize: miniaturize(nil)
        case .none: break
        }
    }
}

/// Transparent window chrome. Keystone hides the real title bar, so its own top
/// bar does the title bar's job: drag to move the window, double-click for the
/// system action (Zoom by default). Controls drawn in front keep their clicks.
@MainActor
public final class WindowDragView: NSView {
    override public var mouseDownCanMoveWindow: Bool { true }

    override public func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            window.performTitleBarDoubleClick()
        } else {
            window.performDrag(with: event)
        }
    }
}

/// `WindowDragView` for SwiftUI: put it behind a top bar with `.background`.
public struct WindowDragArea: NSViewRepresentable {
    public init() {}
    public func makeNSView(context: Context) -> WindowDragView { WindowDragView() }
    public func updateNSView(_ view: WindowDragView, context: Context) {}
}
