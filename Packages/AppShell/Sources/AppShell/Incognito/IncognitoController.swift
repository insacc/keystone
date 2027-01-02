import AppKit
import BrowserCore

/// Opens incognito windows and owns the one session they share: a second `Shell` whose
/// store, engine profile and icons live only in memory. Closing the last window ends it.
@MainActor
public final class IncognitoController {
    static let commandID = "window.newIncognito"

    private weak var main: Shell?
    private let sharedCommandIDs: [String]
    private let installFeatures: (FeatureRegistry) -> Void
    /// The open session, if any.
    private(set) var session: Shell?
    /// The latest `openWindow()`. The next one waits for it, so two cannot both start a session.
    private var opening: Task<Void, Never>?
    /// Replaced in tests.
    var makeStore: () throws -> BrowserStore = { try BrowserStore.inMemory() }
    var reportFailure: (any Error) -> Void = { error in
        let alert = NSAlert()
        alert.messageText = IncognitoText.failureTitle
        alert.informativeText = "\(error)"
        alert.runModal()
    }

    /// Adds New Incognito Window to `main`. `installFeatures` runs for every session.
    /// Commands in `sharedCommandIDs` act on `main` from incognito windows too.
    public init(main: Shell, sharedCommandIDs: [String], installFeatures: @escaping (FeatureRegistry) -> Void) {
        self.main = main
        self.sharedCommandIDs = sharedCommandIDs
        self.installFeatures = installFeatures
        main.incognito = self
        main.registry.commands.register(Command(
            id: Self.commandID, title: IncognitoText.newWindow, keywords: ["private"],
            shortcut: KeyboardShortcut("n", modifiers: [.command, .shift]), menu: .file,
            isEnabled: { [weak main] in main?.isReady == true },
            action: { [weak self] in self?.openWindow() }))
    }

    public var isOpen: Bool { session != nil }

    // MARK: Opening

    /// Opens an incognito window, starting a session when none is open.
    public func openWindow() {
        opening = Task { [previous = opening] in
            await previous?.value
            await openNextWindow()
        }
    }

    private func openNextWindow() async {
        if let session {
            await session.newWindow()
            return
        }
        do {
            let opener = main?.windowController?.window
            let shell = try await startSession()
            await shell.showWindow(cascadingFrom: opener)
            takeMenuBar(shell)
        } catch {
            reportFailure(error)
        }
    }

    /// Waits for the windows asked for so far (tests).
    func finishOpening() async { await opening?.value }

    /// Builds everything a session needs; shows nothing. Public for the app's feature check, which
    /// ends it with `sessionEnded()`.
    public func startSession() async throws -> Shell {
        guard let main else { throw CancellationError() }
        let store = try makeStore()
        do {
            try await store.copySettings(from: main.store)
            if let space = try await store.spaces().first {
                try await store.updateSpace(space.id) {
                    $0.name = IncognitoText.sessionName
                    $0.icon = IncognitoText.symbol
                }
            }
        } catch {
            store.discard()
            throw error
        }
        let shell = Shell(store: store, engine: main.engine, engineStorageRoot: main.tabManager.engineStorageRoot,
                          isIncognito: true)
        shell.incognito = self
        shell.present = main.present
        installFeatures(shell.registry)
        for id in sharedCommandIDs { forward(id, from: shell.registry.commands, to: main.registry.commands) }
        shell.tabManager.eventHooks.activationRequested = { [weak shell] tab in
            guard let shell, let id = shell.tabManager.sidebarItemID(for: tab) else { return }
            Task { await shell.reveal(id) }
        }
        session = shell
        return shell
    }

    /// Lists one of the normal session's commands in an incognito one. It is looked up again
    /// each time it runs: its owner may have replaced it (a downloaded update does).
    private func forward(_ id: String, from session: CommandRegistry, to main: CommandRegistry) {
        guard var command = main.command(id) else { return }
        command.shortcut = main.defaultShortcut(for: id)  // the person's own choice is in the copied settings
        command.isEnabled = { [weak main] in main?.command(id)?.isEnabled() ?? false }
        command.action = { [weak main] in main?.perform(id) }
        session.register(command)
    }

    // MARK: The menu bar

    /// The menu bar follows the window in use: its commands act on that window's session.
    func takeMenuBar(_ shell: Shell) {
        guard !shell.ownsMenuBar else { return }
        let other = shell === main ? session : main
        other?.ownsMenuBar = false
        // Like moving between two windows of one session: what floated over the other one closes.
        other?.overlays.hideAll()
        other?.registry.library.close()
        shell.ownsMenuBar = true
        shell.rebuildMenu()
    }

    /// The normal window was hidden: shortcuts must not act on it unseen.
    func giveMenuBarToSession() {
        if let session { takeMenuBar(session) }
    }

    // MARK: Ending

    /// With the normal window hidden nothing would be left on screen, so closing the last
    /// incognito window quits, through the normal session, which saves first.
    func lastWindowShouldClose() -> Bool {
        guard let main, main.isWindowHidden else { return true }
        main.quit()
        return false
    }

    /// Forgets the session and erases what it kept. Its last window calls this when it closes.
    public func sessionEnded() {
        guard let ended = session else { return }
        session = nil
        ended.ownsMenuBar = false
        if let main {
            main.ownsMenuBar = true
            main.rebuildMenu()
        }
        ended.tearDown()
    }
}
