import AppKit
import AppShell

/// Checks the commands of the app as it ships: every feature module installed, in the normal
/// session and in an incognito one that shows no window. No package can test this, as features never import each
/// other, so the hidden UI tour runs it and `scripts/check.sh` fails on any problem it reports.
@MainActor
enum FeatureCheck {
    private static let newIncognitoWindow = "window.newIncognito"
    /// Open History, New Space and New Live Folder.
    private static let normalOnly = ["history.show", "space.new", "sidebar.newLiveFolder"]

    /// One line per problem. Never `openWindow()`: it shows a window, and a modal alert when it fails.
    static func problems(main: Shell, incognito: IncognitoController) async -> [String] {
        var problems = conflicts(in: main, name: "normal")
        let commands = main.registry.commands
        let shortcut = KeyboardShortcut("n", modifiers: [.command, .shift])
        let command = commands.command(newIncognitoWindow)
        if command?.title != "New Incognito Window" || command?.shortcut != shortcut || command?.menu != .file {
            problems.append("New Incognito Window is not in the File menu with \(shortcut)")
        }
        // Without this the absence below would prove nothing.
        for id in normalOnly where commands.command(id) == nil { problems.append("the normal session has no \(id)") }

        let session: Shell
        do {
            session = try await incognito.startSession()
        } catch {
            return problems + ["no incognito session started: \(error)"]
        }
        defer { incognito.sessionEnded() }
        await session.tabManager.start()
        problems += conflicts(in: session, name: "incognito")
        for id in normalOnly where session.registry.commands.command(id) != nil {
            problems.append("the incognito session has \(id)")
        }
        for id in AppFeatures.sharedCommandIDs
        where commands.command(id) != nil && session.registry.commands.command(id) == nil {
            problems.append("the incognito session has no \(id)")
        }
        return problems
    }

    private static func conflicts(in shell: Shell, name: String) -> [String] {
        let registry = shell.registry
        var problems = registry.shortcuts.conflicts.map { "\(name) shortcut \($0.key) runs \($0.value.sorted())" }
        for command in registry.commands.commands {
            if let standard = command.shortcut.flatMap({ ShortcutRegistry.standardShortcuts[$0] }) {
                problems.append("\(name) command \(command.id) takes the shortcut of \(standard)")
            }
        }
        return problems
    }
}
