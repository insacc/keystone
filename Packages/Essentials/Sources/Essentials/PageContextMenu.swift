import AppKit
import AppShell
import BrowserCore
import EngineKit
import UniformTypeIdentifiers

/// The menu's running image fetches. A class, so every copy of the menu shares them.
@MainActor
final class ImageFetches {
    private var running: [UUID: Task<Void, Never>] = [:]
    private var hasEnded = false

    func start(_ work: @escaping @MainActor () async -> Void) {
        guard !hasEnded else { return }
        let id = UUID()
        running[id] = Task {
            await work()
            running[id] = nil
        }
    }

    /// Cancels them all and starts no more (the end of an incognito session).
    func end() {
        hasEnded = true
        for task in running.values { task.cancel() }
    }
}

/// Builds the page's right-click menu as a native NSMenu from the engine's params.
@MainActor
struct PageContextMenu {
    let tabs: TabManager
    var toaster: Toaster?
    /// Fetches a resource (image save/copy). Replaced in tests.
    var fetch: (URL) async throws -> Data = { url in
        try await URLSession(configuration: .ephemeral).data(from: url).0
    }
    let fetches = ImageFetches()
    /// Asks where to save an image, given a name; nil when cancelled. Replaced in tests.
    var chooseDestination: @MainActor (String) -> URL? = Self.askForDestination
    /// Replaced in tests.
    var pasteboard = NSPasteboard.general
    var log: (String) -> Void = { NSLog("%@", $0) }
    /// See `DownloadsModel.applyQuarantine`.
    var applyQuarantine: (URL, [String: Any]) -> Void = DownloadsModel.setQuarantine

    func menu(for tab: any EngineTab, params: ContextMenuParams) -> NSMenu {
        let menu = NSMenu()
        // Keep the items' own enabled flags; AppKit would otherwise enable every item that has a target.
        menu.autoenablesItems = false
        if let link = params.linkURL { addLinkItems(link, tab: tab, to: menu) }
        if params.mediaKind == .image, let image = params.mediaURL { addImageItems(image, tab: tab, to: menu) }
        if params.isEditable {
            addEditingItems(params, tab: tab, to: menu)
        } else if !params.selectionText.isEmpty {
            addSelectionItems(params.selectionText, tab: tab, to: menu)
        }
        if menu.items.isEmpty { addPageItems(tab, to: menu) }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Inspect Element") { tab.showDevTools() })
        return menu
    }

    // MARK: Sections

    private func addLinkItems(_ link: URL, tab: any EngineTab, to menu: NSMenu) {
        let placement = placementBelow(tab)
        menu.addItem(ClosureMenuItem(title: "Open Link in New Tab") {
            Task { await openInBackground(link, placement: placement) }
        })
        let others = tabs.spaces.filter { $0.id != tabs.activeSpaceID }
        if !others.isEmpty {
            let item = NSMenuItem(title: "Open Link in Space", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for space in others {
                submenu.addItem(ClosureMenuItem(title: space.name) {
                    Task { _ = try? await tabs.store.createTab(in: space.id, url: link.absoluteString) }
                })
            }
            item.submenu = submenu
            menu.addItem(item)
        }
        menu.addItem(ClosureMenuItem(title: "Copy Link") { copy(link.absoluteString, toast: "Link copied") })
        menu.addItem(.separator())
    }

    private func addImageItems(_ image: URL, tab: any EngineTab, to menu: NSMenu) {
        let placement = placementBelow(tab)
        menu.addItem(ClosureMenuItem(title: "Open Image in New Tab") {
            Task { await openInBackground(image, placement: placement) }
        })
        menu.addItem(ClosureMenuItem(title: "Save Image As…") {
            fetches.start { await saveImage(image, page: tab.state.url) }
        })
        menu.addItem(ClosureMenuItem(title: "Copy Image") { fetches.start { await copyImage(image) } })
        menu.addItem(ClosureMenuItem(title: "Copy Image Address") { copy(image.absoluteString, toast: "Copied") })
        menu.addItem(.separator())
    }

    private func addSelectionItems(_ text: String, tab: any EngineTab, to menu: NSMenu) {
        menu.addItem(ClosureMenuItem(title: "Copy") { tab.perform(.copy) })
        addSearchItem(text, to: menu)
    }

    private func addEditingItems(_ params: ContextMenuParams, tab: any EngineTab, to menu: NSMenu) {
        if params.misspelledWord != nil {
            for suggestion in params.spellingSuggestions.prefix(5) {
                menu.addItem(ClosureMenuItem(title: suggestion) {
                    Task { _ = try? await tab.executeJavaScript(Self.replaceSelectionScript(suggestion), userGesture: true) }
                })
            }
            if params.spellingSuggestions.isEmpty {
                menu.addItem(ClosureMenuItem(title: "No Guesses Found", enabled: false) {})
            }
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem(title: "Cut", enabled: params.canCut) { tab.perform(.cut) })
        menu.addItem(ClosureMenuItem(title: "Copy", enabled: params.canCopy) { tab.perform(.copy) })
        menu.addItem(ClosureMenuItem(title: "Paste", enabled: params.canPaste) { tab.perform(.paste) })
        menu.addItem(ClosureMenuItem(title: "Paste and Match Style", enabled: params.canPaste) {
            tab.perform(.pasteAndMatchStyle)
        })
        menu.addItem(ClosureMenuItem(title: "Select All") { tab.perform(.selectAll) })
        if !params.selectionText.isEmpty {
            menu.addItem(.separator())
            addSearchItem(params.selectionText, to: menu)
        }
    }

    private func addSearchItem(_ text: String, to menu: NSMenu) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = AddressInput.searchURL(trimmed, template: tabs.searchTemplate) else { return }
        let shown = trimmed.count > 30 ? String(trimmed.prefix(30)) + "…" : trimmed
        menu.addItem(ClosureMenuItem(title: "Search for \u{201C}\(shown)\u{201D}") {
            Task { await tabs.openTab(url) }
        })
    }

    private func addPageItems(_ tab: any EngineTab, to menu: NSMenu) {
        menu.addItem(ClosureMenuItem(title: "Back", enabled: tab.state.canGoBack) { tab.goBack() })
        menu.addItem(ClosureMenuItem(title: "Forward", enabled: tab.state.canGoForward) { tab.goForward() })
        menu.addItem(ClosureMenuItem(title: "Reload") { tab.reload() })
        menu.addItem(.separator())
        if let url = tab.state.url {
            menu.addItem(ClosureMenuItem(title: "Copy Page URL") { copy(url.absoluteString, toast: "Copied") })
        }
        menu.addItem(ClosureMenuItem(title: "Print…") { tab.print() })
    }

    // MARK: Placement

    /// Where a tab opened from `tab`'s context menu goes: right below it when it is a
    /// top-level Today tab of the active space, else the top of Today.
    private func placementBelow(_ tab: any EngineTab) -> Placement<SidebarItemID> {
        guard let id = tabs.tabStates.keys.first(where: { tabs.liveTab(for: $0) === tab }),
              let item = tabs.item(id),
              item.section == .today, item.parentID == nil,
              item.spaceID == tabs.activeSpaceID else { return .top }
        return .after(id)
    }

    /// Opens `url` as a background tab at `placement`; falls back to the top of Today when
    /// the anchor is gone by click time (closed, archived, or the space changed).
    private func openInBackground(_ url: URL, placement: Placement<SidebarItemID>) async {
        if await tabs.openTab(url, placement: placement, activate: false) == nil, placement != .top {
            await tabs.openTab(url, activate: false)
        }
    }

    // MARK: Actions

    func copy(_ text: String, toast: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        toaster?.show(toast, icon: "link")
    }

    func copyImage(_ url: URL) async {
        guard let data = try? await fetch(url), !Task.isCancelled, let image = NSImage(data: data) else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
        toaster?.show("Image copied", icon: "photo")
    }

    func saveImage(_ url: URL, page: URL?) async {
        let name = url.lastPathComponent.isEmpty || url.scheme == "data" ? "image" : url.lastPathComponent
        guard let target = chooseDestination(DownloadsModel.sanitized(name)) else { return }
        await save(url, to: target, page: page)
    }

    private static func askForDestination(name: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url : nil
    }

    func save(_ url: URL, to target: URL, page: URL?) async {
        do {
            try Task.checkCancellation()  // the session can end while the save panel is up
            let data = try await fetch(url)
            try Task.checkCancellation()
            try data.write(to: target, options: .atomic)
            // macOS keeps these URLs on disk: an incognito session leaves them out.
            applyQuarantine(target, DownloadsModel.quarantineProperties(source: tabs.isIncognito ? nil : url,
                                                                        page: tabs.isIncognito ? nil : page))
        } catch {
            guard !Task.isCancelled else { return }
            // The system log is on disk, and the error can name the address too.
            log(tabs.isIncognito ? "Essentials: cannot save an image" : "Essentials: cannot save \(url): \(error)")
        }
    }

    static func replaceSelectionScript(_ text: String) -> String {
        let data = (try? JSONEncoder().encode(text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return "document.execCommand('insertText', false, \(data))"
    }
}
