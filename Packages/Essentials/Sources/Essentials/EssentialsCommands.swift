import AppKit
import AppShell

extension Essentials {
    /// Menu group numbers within a menu (separators go between groups).
    private enum Group {
        static let find = 5
        static let zoom = 3
        static let print = 4
        static let select = 3
        static let cycle = 4
        static let pin = 5
        static let mute = 5
    }

    func registerCommands() {
        let commands: [Command] = [
            Command(id: "find.show", title: "Find…", keywords: ["search page", "find in page"],
                    shortcut: KeyboardShortcut("f"), menu: .edit, menuGroup: Group.find) { [self] in showFind() },
            Command(id: "find.next", title: "Find Next", shortcut: KeyboardShortcut("g"), menu: .edit,
                    menuGroup: Group.find) { [self] in
                if find.query.isEmpty { showFind() } else { Task { await find.next() } }
            },
            Command(id: "find.previous", title: "Find Previous", shortcut: KeyboardShortcut("g", modifiers: [.command, .shift]),
                    menu: .edit, menuGroup: Group.find) { [self] in Task { await find.previous() } },
            Command(id: "zoom.in", title: "Zoom In", keywords: ["bigger", "larger"], shortcut: KeyboardShortcut("="),
                    menu: .view, menuGroup: Group.zoom) { [self] in Task { await zoom.zoomIn() } },
            Command(id: "zoom.out", title: "Zoom Out", keywords: ["smaller"], shortcut: KeyboardShortcut("-"),
                    menu: .view, menuGroup: Group.zoom) { [self] in Task { await zoom.zoomOut() } },
            Command(id: "zoom.reset", title: "Actual Size", keywords: ["zoom reset", "100%"], shortcut: KeyboardShortcut("0"),
                    menu: .view, menuGroup: Group.zoom) { [self] in Task { await zoom.reset() } },
            Command(id: "page.print", title: "Print…", shortcut: KeyboardShortcut("p"), menu: .file, menuGroup: Group.print,
                    isEnabled: { [tabs] in tabs.activeTab != nil }, action: { [tabs] in tabs.activeTab?.print() }),
            Command(id: "page.exportPDF", title: "Export as PDF…", keywords: ["save pdf"], menu: .file,
                    menuGroup: Group.print, isEnabled: { [tabs] in tabs.activeTab != nil },
                    action: { [self] in exportPDF() }),
            Command(id: "file.open", title: "Open File…", keywords: ["html", "local file"], shortcut: KeyboardShortcut("o"),
                    menu: .file, menuGroup: 0) { [self] in openFile() },
            Command(id: "tab.copyURL", title: "Copy URL", keywords: ["link", "share"],
                    shortcut: KeyboardShortcut("c", modifiers: [.command, .shift]), menu: .edit,
                    isEnabled: { [tabs] in tabs.activeTab?.state.url != nil }, action: { [self] in copyURL() }),
            Command(id: "downloads.show", title: "Downloads", keywords: ["files"],
                    shortcut: KeyboardShortcut("l", modifiers: [.command, .option]), menu: .view,
                    menuGroup: 6) { [self] in showDownloads() },
            Command(id: "tab.togglePin", title: "Pin / Unpin Tab", keywords: ["pin", "unpin", "keep"],
                    shortcut: KeyboardShortcut("d"), menu: .tabs, menuGroup: Group.pin,
                    isEnabled: { [tabs] in tabs.activeItemID != nil },
                    action: { [switcher] in Task { await switcher.togglePin() } }),
            muteCommand,
            Command(id: "tab.nextRecent", title: "Next Recent Tab", keywords: ["switch tab"],
                    shortcut: KeyboardShortcut("\t", modifiers: [.control]), menu: .tabs, menuGroup: Group.cycle) { [switcher] in
                Task { await switcher.cycle(forward: true) }
            },
            Command(id: "tab.previousRecent", title: "Previous Recent Tab",
                    shortcut: KeyboardShortcut("\t", modifiers: [.control, .shift]), menu: .tabs,
                    menuGroup: Group.cycle) { [switcher] in
                Task { await switcher.cycle(forward: false) }
            },
        ]
        commands.forEach(registry.commands.register)
        registerTabSelection()
    }

    /// ⌃⌘M: mutes or unmutes the active tab.
    private var muteCommand: Command {
        Command(id: "tab.toggleMute", title: "Mute / Unmute Tab",
                keywords: ["mute", "unmute", "sound", "audio", "silence"],
                shortcut: KeyboardShortcut("m", modifiers: [.command, .control]), menu: .tabs,
                menuGroup: Group.mute, isEnabled: { [tabs] in tabs.activeTab != nil },
                action: { [tabs] in
                    guard let tab = tabs.activeTab else { return }
                    tab.setMuted(!tab.state.isMuted)
                })
    }

    /// ⌘1…⌘8 and ⌘9.
    private func registerTabSelection() {
        var commands = [
            Command(id: "tab.selectLast", title: "Select Last Tab", shortcut: KeyboardShortcut("9"), menu: .tabs,
                    menuGroup: Group.select) { [switcher] in Task { await switcher.selectLast() } },
        ]
        for number in 1...8 {
            commands.append(Command(id: "tab.select\(number)", title: "Select Favorite or Pinned Tab \(number)",
                                    shortcut: KeyboardShortcut("\(number)"), menu: .tabs,
                                    menuGroup: Group.select) { [switcher] in
                Task { await switcher.select(number: number) }
            })
        }
        commands.forEach(registry.commands.register)
    }
}
