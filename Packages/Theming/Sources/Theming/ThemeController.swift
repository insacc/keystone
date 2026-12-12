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
    }

    func stop() {
        running = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    // MARK: Palettes

    /// The space's theme: its own, else a subtle one from its colour, else none.
    func theme(for space: Space) -> SpaceTheme? {
        SpaceTheme.decode(space.theme) ?? spaceColors[space.id.rawValue].map(SpaceTheme.init(seedHex:))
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
