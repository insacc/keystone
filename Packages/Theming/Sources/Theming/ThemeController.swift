import AppKit
import AppShell
import BrowserCore
import DesignSystem
import Observation

/// Keeps `Palette` on the active space's theme: cross-fades on a space switch
/// and follows the fingers during a swipe.
@MainActor
final class ThemeController {
    /// Spaces' plain colours (from the Spaces feature's setting), for spaces without a theme.
    static let spaceColorsKey = "spaces.colors"

    let tabs: TabManager
    private var spaceColors: [String: String] = [:]
    private var lastSpaceID: SpaceID?
    private var lastSpaces: [Space] = []
    private var observers: [NSObjectProtocol] = []
    /// Follows the app's own appearance (`NSApp.appearance`), not only the system's.
    private var appearanceObservation: NSKeyValueObservation?
    private var running = false
    /// Overridable in tests (NSApp is not running there).
    var systemIsDark: () -> Bool = {
        (NSApp as NSApplication?)?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    func start() {
        guard !running else { return }
        running = true
        Task { await loadColors() }
        observe()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: SpaceTransition.progress, object: nil, queue: .main) { [weak self] note in
            guard let transition = SpaceTransition(note) else { return }
            MainActor.assumeIsolated { self?.follow(transition) }
        })
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply(animated: true) }
        })
        appearanceObservation = (NSApp as NSApplication?)?.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.apply(animated: true) }
        }
    }

    func stop() {
        running = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        appearanceObservation?.invalidate()
        appearanceObservation = nil
    }

    // MARK: Palettes

    /// Arc gives every space a colour. These are the defaults a space with no theme
    /// and no stored colour falls back to, picked by its position among the spaces.
    static let defaultSeeds = [
        "#8B5CF6",  // violet
        "#2563EB",  // blue
        "#0D9488",  // teal
        "#EA580C",  // orange
        "#DB2777",  // pink
        "#16A34A",  // green
        "#D97706",  // amber
        "#0891B2",  // cyan
    ]

    /// A stable default seed for a space with no colour of its own: by its index in the
    /// space list, so each space in a window gets a different one.
    func defaultSeed(for space: Space) -> String {
        let index = tabs.spaces.firstIndex { $0.id == space.id } ?? 0
        return Self.defaultSeeds[index % Self.defaultSeeds.count]
    }

    /// The space's theme: its own, else one from its stored colour, else an Arc-like default.
    func theme(for space: Space) -> SpaceTheme? {
        if let theme = SpaceTheme.decode(space.theme) { return theme }
        return SpaceTheme(seedHex: spaceColors[space.id.rawValue] ?? defaultSeed(for: space))
    }

    func palette(for space: Space?) -> ThemePalette? {
        guard let space, let theme = theme(for: space) else { return nil }
        return ThemeDerivation.palette(for: theme, systemIsDark: systemIsDark())
    }

    /// Applies the active space's palette and every space's accent.
    func apply(animated: Bool) {
        let space = tabs.activeSpace
        var accents: [String: RGBAColor] = [:]
        for space in tabs.spaces {
            if let palette = palette(for: space) { accents[space.id.rawValue] = palette.accent }
        }
        Palette.spaceAccents = accents
        if let palette = palette(for: space) {
            Palette.apply(palette, themed: true, animated: animated)
        } else {
            Palette.apply(.system, themed: false, animated: animated)
        }
    }

    /// During a swipe: between the two spaces' palettes.
    func follow(_ transition: SpaceTransition) {
        let spaces = tabs.spaces
        let source = palette(for: spaces.first { $0.id == transition.source }) ?? .system
        let destination = palette(for: spaces.first { $0.id == transition.destination }) ?? .system
        Palette.apply(source.blended(with: destination, transition.fraction), themed: true, animated: false)
    }

    func loadColors() async {
        spaceColors = (try? await tabs.store.setting(Self.spaceColorsKey, as: [String: String].self)) ?? [:]
        apply(animated: false)
    }

    /// Re-applies when the active space or any space's theme changes.
    private func observe() {
        guard running else { return }
        withObservationTracking {
            _ = tabs.activeSpaceID
            _ = tabs.spaces
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.changed()
                self.observe()
            }
        }
    }

    private func changed() {
        let spaceChanged = tabs.activeSpaceID != lastSpaceID
        let spacesChanged = tabs.spaces != lastSpaces
        lastSpaceID = tabs.activeSpaceID
        lastSpaces = tabs.spaces
        if spaceChanged {
            apply(animated: true)
        } else if spacesChanged {
            // An edited space may have a new theme or colour (the colour lives in
            // settings and is saved just after the space).
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                await loadColors()
            }
        }
    }
}
