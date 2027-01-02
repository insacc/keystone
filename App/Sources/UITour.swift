import AppKit
import AppShell
import BrowserCore
import Importers

/// A hands-off walk through the app's screens for visual review (`scripts/ui-tour.sh`).
///
/// Set `KEYSTONE_UI_TOUR=<folder>` (with `KEYSTONE_DATA_DIR` pointing at an empty
/// scratch profile). The app fills the profile with made-up spaces and tabs and steps
/// through each screen. With `KEYSTONE_UI_TOUR_HIDDEN=1` (the script's default), every
/// window sits under the wallpaper, the app has no Dock icon and never activates (see
/// `HiddenTour`), and leaks are logged to `hidden-violations.txt`. Without it, windows
/// appear on screen but the app still never activates itself. At every step it writes
/// `<NN>-<name>.ready` (the window numbers to capture) and waits for the script to
/// write `<NN>-<name>.done`. It quits when the tour is over.
@MainActor
struct UITour {
    let folder: URL
    let shell: Shell
    let incognito: IncognitoController

    static var folder: URL? {
        ProcessInfo.processInfo.environment["KEYSTONE_UI_TOUR"].map { URL(fileURLWithPath: $0) }
    }

    /// Made-up data: Favorites, pinned tabs with a folder, and Today tabs in two spaces.
    static func seed(_ store: BrowserStore) async throws {
        func link(_ url: String, _ title: String) -> ImportedLink { ImportedLink(url: url, title: title) }
        let home = ImportedSpace(
            id: "tour-home", name: "Home", icon: "🏠", colorHex: "#8B5CF6",
            pinned: [
                .folder(title: "Reading", children: [
                    .link(link("https://www.swift.org/blog/", "Swift.org Blog")),
                    .link(link("https://developer.apple.com/news/", "Apple Developer News")),
                ]),
                .link(link("https://news.ycombinator.com/", "Hacker News")),
                .link(link("https://www.apple.com/", "Apple")),
            ],
            today: [
                link("https://en.wikipedia.org/wiki/Web_browser", "Web browser - Wikipedia"),
                link("https://www.wikipedia.org/", "Wikipedia"),
                link("https://github.com/", "GitHub"),
            ])
        let work = ImportedSpace(
            id: "tour-work", name: "Work", icon: "💼", colorHex: "#2563EB",
            pinned: [.link(link("https://github.com/trending", "Trending repositories"))],
            today: [link("https://developer.mozilla.org/", "MDN Web Docs")])
        let plan = BrowserImport(kind: .arc, spaces: [home, work], favorites: [
            link("https://www.youtube.com/", "YouTube"),
            link("https://github.com/", "GitHub"),
            link("https://www.figma.com/", "Figma"),
            link("https://calendar.google.com/", "Google Calendar"),
            link("https://mail.google.com/", "Gmail"),
            link("https://maps.google.com/", "Google Maps"),
        ])
        _ = try await ImportWriter(store: store).write(plan, choices: .all(plan))
    }

    /// One screen of the tour: what to do before capturing it, and how to undo it after.
    private struct Step {
        var name: String
        var settle: Double = 2
        var enter: @MainActor (Shell) async -> Void
        var leave: @MainActor (Shell) async -> Void = { _ in }
    }

    private var steps: [Step] {
        [
            Step(name: "sidebar", settle: 6) { _ in },
            Step(name: "pinned-active", settle: 4) { shell in
                if let pinned = shell.tabManager.contents.pinned.first(where: { $0.item.kind == .tab }) {
                    await shell.tabManager.activate(pinned.id)
                }
            },
            Step(name: "command-bar", enter: { $0.registry.commands.perform("tab.new") }, leave: Self.closePanels),
            Step(name: "sidebar-hidden", enter: { $0.registry.commands.perform("sidebar.toggle") },
                 leave: { $0.registry.commands.perform("sidebar.toggle") }),
            Step(name: "split-view", settle: 5, enter: { shell in
                // Split view pairs the active tab with the previous one: visit a Today tab first.
                let pinned = shell.tabManager.activeItemID
                if let today = shell.tabManager.contents.today.first(where: { $0.item.kind == .tab }) {
                    await shell.tabManager.activate(today.id)
                    try? await Task.sleep(for: .seconds(2))
                }
                if let pinned { await shell.tabManager.activate(pinned) }
                shell.registry.commands.perform("split.withRecent")
            }, leave: { $0.registry.commands.perform("split.separate") }),
            Step(name: "find", enter: { $0.registry.commands.perform("find.show") }, leave: Self.closePanels),
            // DevTools once crashed the app (CEF 158 CHECK on docked DevTools, #94).
            Step(name: "devtools", settle: 5, enter: { $0.registry.commands.perform("page.devtools") },
                 leave: { $0.registry.commands.perform("page.devtools") }),
            // Docked DevTools creates a second browser in a view of its own; closing it, or
            // its tab, before that browser exists once crashed the app (freed host view).
            Step(name: "devtools-stress", settle: 4) { shell in
                for delay in [0, 10, 50, 150, 400, 1000] {
                    shell.registry.commands.perform("page.devtools")
                    try? await Task.sleep(for: .milliseconds(delay))
                    shell.registry.commands.perform("page.devtools")
                }
                for delay in [0, 50, 400] {
                    guard let url = URL(string: "https://example.com/?devtools=\(delay)"),
                          let id = await shell.tabManager.openTab(url) else { continue }
                    try? await Task.sleep(for: .seconds(2))
                    shell.registry.commands.perform("page.devtools")
                    try? await Task.sleep(for: .milliseconds(delay))
                    await shell.tabManager.close(id)
                }
            },
            Step(name: "space-work", settle: 5) { $0.registry.commands.perform("space.next") },
            Step(name: "space-home", settle: 3) { $0.registry.commands.perform("space.previous") },
            Step(name: "note", settle: 2) { $0.registry.commands.perform("note.new") },
            Step(name: "library", enter: { $0.registry.commands.perform("library.show") }, leave: Self.closeLibrary),
            Step(name: "archive", enter: { $0.registry.commands.perform("archive.show") }, leave: Self.closeLibrary),
            Step(name: "library-downloads", enter: { $0.registry.library.show("downloads") }, leave: Self.closeLibrary),
            Step(name: "library-notes", enter: { $0.registry.library.show("notes") }, leave: Self.closeLibrary),
            Step(name: "library-spaces", enter: { $0.registry.library.show("spaces") }, leave: Self.closeLibrary),
            Step(name: "downloads", enter: { $0.registry.commands.perform("downloads.show") }, leave: Self.closePanels),
            Step(name: "licenses", settle: 3) { $0.registry.commands.perform("help.licenses") },
            Step(name: "settings", enter: { $0.registry.commands.perform("app.settings") }, leave: Self.closeOtherWindows),
            Step(name: "import", settle: 3, enter: { $0.registry.commands.perform("import.browser") },
                 leave: Self.closeOtherWindows),
            // The form in builds with a KEYSTONE_FEEDBACK_PROJECT, else a GitHub tab.
            Step(name: "feedback", settle: 3, enter: { $0.registry.commands.perform("feedback.bug") },
                 leave: Self.closeOtherWindows),
            Step(name: "quick-window", settle: 5, enter: { $0.registry.commands.perform("quickWindow.new") },
                 leave: Self.closeOtherWindows),
            Step(name: "light-mode", settle: 3, enter: { _ in NSApp.appearance = NSAppearance(named: .aqua) },
                 leave: { _ in NSApp.appearance = nil }),
        ]
    }

    private static var stepFilter: [String]? {
        ProcessInfo.processInfo.environment["KEYSTONE_UI_TOUR_STEPS"]?.split(separator: ",").map(String.init)
    }

    /// `KEYSTONE_UI_TOUR_STEPS=sidebar,note` runs only those steps.
    private var selectedSteps: [(Int, Step)] {
        let only = Self.stepFilter
        return steps.enumerated().filter { only?.contains($0.element.name) ?? true }.map { ($0.offset, $0.element) }
    }

    func run() async {
        let main = shell.windowController?.window
        // `KEYSTONE_UI_TOUR_OPEN=<url>` opens a tab first (e.g. to set up a relaunch).
        if let open = ProcessInfo.processInfo.environment["KEYSTONE_UI_TOUR_OPEN"], let url = URL(string: open) {
            await shell.tabManager.openTab(url)
            try? await Task.sleep(for: .seconds(4))
        }
        // An empty start opens the command bar; the steps start from a clear window.
        try? await Task.sleep(for: .seconds(1))
        await Self.closePanels(shell)
        if Self.stepFilter == nil {
            let problems = await FeatureCheck.problems(main: shell, incognito: incognito)
            print("feature check: \(problems.count) problems")
            if !problems.isEmpty { appendViolations(problems.map { "features: \($0)" }) }
        }
        for (index, step) in selectedSteps {
            let name = String(format: "%02d-%@", index + 1, step.name)
            await step.enter(shell)
            try? await Task.sleep(for: .seconds(step.settle))
            let windows = NSApp.windows.filter { $0.isVisible && $0.windowNumber > 0 }
            // The main window first, then whatever the step opened.
            let ordered = windows.filter { $0 === main } + windows.filter { $0 !== main }
            let numbers = ordered.map { String($0.windowNumber) }.joined(separator: " ")
            for window in NSApp.windows {
                print("tour \(name): \(type(of: window)) '\(window.title)' #\(window.windowNumber)",
                      "visible=\(window.isVisible) frame=\(window.frame)",
                      "level=\(window.level.rawValue) ignoresMouseEvents=\(window.ignoresMouseEvents)")
            }
            if HiddenTour.isEnabled {
                let problems = HiddenTour.violations(in: NSApp)
                if !problems.isEmpty {
                    appendViolations(problems.map { "\(name): \($0)" })
                }
            }
            write(numbers, to: "\(name).ready")
            await waitForFile("\(name).done")
            await step.leave(shell)
            try? await Task.sleep(for: .seconds(0.5))
        }
        write("", to: "finished")
        shell.quit()
    }

    private func write(_ text: String, to file: String) {
        try? Data(text.utf8).write(to: folder.appendingPathComponent(file))
    }

    /// Hidden mode: windows that left it, or app activation. The tour carries on so
    /// every leak is reported in one run; the script fails if the file is not empty.
    private func appendViolations(_ lines: [String]) {
        let url = folder.appendingPathComponent("hidden-violations.txt")
        let data = Data(lines.map { $0 + "\n" }.joined().utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    private func waitForFile(_ file: String) async {
        let url = folder.appendingPathComponent(file)
        for _ in 0..<150 where !FileManager.default.fileExists(atPath: url.path) {
            try? await Task.sleep(for: .seconds(0.2))
        }
    }

    /// Closes panels that float over the main window (command bar, find bar, switchers).
    private static func closePanels(_ shell: Shell) async {
        for window in NSApp.windows where window is NSPanel && window.isVisible { window.orderOut(nil) }
    }

    private static func closeLibrary(_ shell: Shell) async {
        shell.registry.library.close()
    }

    /// Closes every window except the main one.
    private static func closeOtherWindows(_ shell: Shell) async {
        let main = shell.windowController?.window
        for window in NSApp.windows where window !== main && window.isVisible {
            if window is NSPanel { window.orderOut(nil) } else { window.close() }
        }
    }
}
