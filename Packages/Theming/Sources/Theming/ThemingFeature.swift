import AppShell
import BrowserCore
import SwiftUI

/// Per-space themes: a colour or gradient, intensity, light/dark, grain.
/// The palette tints the sidebar, the window around the page, the command
/// bar accent and the space switcher, and cross-fades between spaces.
@MainActor
public struct ThemingFeature: KeystoneFeature {
    public static let id = "theming"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        let controller = registry.shell.map { ThemeController(tabs: $0.tabManager) }
        controller?.start()
        // The editor closure keeps the controller alive for the shell's lifetime.
        registry.spaceThemeEditor = { json, seedHex in
            _ = controller
            return AnyView(ThemeEditorView(json: json, seedHex: seedHex))
        }
    }
}
