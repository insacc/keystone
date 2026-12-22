import AppKit
import AppShell
import BrowserCore
import EngineKit
import Observation

/// Quick Window, a small window for one link from another app: a slim bar (domain, copy URL,
/// "Open in <Space>") over the page. It is an ordinary window, not a floating
/// one, so other apps can come in front of it. ⌘O moves the page into the
/// current space; closing the window archives it.
@MainActor
final class QuickWindowController: NSWindowController, NSWindowDelegate {
    static let size = NSSize(width: 900, height: 650)

    let tab: any EngineTab
    private let tabs: TabManager
    private let bar: QuickWindowBar
    private var stateTask: Task<Void, Never>?
    /// Set once the page has moved into a space, so closing does not archive it.
    private var adopted = false
    var onClose: ((QuickWindowController) -> Void)?
    /// Called after the page has moved into a space, to raise the main window.
    var onMovedToSpace: (() -> Void)?

    init(tab: any EngineTab, tabs: TabManager, focusAddress: Bool) {
        self.tab = tab
        self.tabs = tabs
        bar = QuickWindowBar()
        let window = QuickWindowPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                                      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                      backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 320)
        window.setAccessibilityIdentifier("quick-window")
        super.init(window: window)
        window.delegate = self
        window.onMoveToSpace = { [weak self] in self?.moveToSpace(nil) }
        layout(in: window)
        window.center()
        bar.onCopy = { [weak self] in self?.copyURL() }
        bar.onOpenIn = { [weak self] space in self?.moveToSpace(space) }
        bar.onAddress = { [weak self] input in self?.load(input) }
        bar.spaces = { [weak tabs] in tabs?.spaces ?? [] }
        bar.currentSpaceName = { [weak tabs] in tabs?.activeSpace?.name ?? "Space" }
        observeSpaces()
        tab.setHidden(false)
        update(tab.state)
        stateTask = Task { [weak self, tab] in
            for await state in tab.stateUpdates() { self?.update(state) }
        }
        if focusAddress { bar.focusAddress() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func layout(in window: NSWindow) {
        let content = NSView(frame: NSRect(origin: .zero, size: Self.size))
        bar.translatesAutoresizingMaskIntoConstraints = false
        tab.view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bar)
        content.addSubview(tab.view)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: QuickWindowBar.height),
            tab.view.topAnchor.constraint(equalTo: bar.bottomAnchor),
            tab.view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tab.view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tab.view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
    }

    /// Keeps "Open in <Space>" in step with the main window's active space.
    private func observeSpaces() {
        withObservationTracking {
            bar.updateSpaces()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSpaces() }
        }
    }

    private func update(_ state: TabState) {
        bar.show(url: state.url, title: state.title)
        window?.title = state.title.isEmpty ? (state.url?.host() ?? "Quick Window") : state.title
    }

    private func load(_ input: String) {
        guard let url = AddressInput.url(for: input, searchTemplate: tabs.searchTemplate) else { return }
        tab.load(url)
        window?.makeFirstResponder(tab.view)
    }

    func copyURL() {
        guard let url = tab.state.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    /// The page's address; nil while the window is empty (a new browser reports about:blank).
    private var pageURL: URL? {
        guard let url = tab.state.url, url.scheme != "about" else { return nil }
        return url
    }

    /// Moves the page into a space (nil: the current one) as a Today tab.
    /// Does nothing while the window is empty.
    func moveToSpace(_ space: SpaceID?) {
        guard let space = space ?? tabs.activeSpaceID, pageURL != nil else { return }
        adopted = true
        tab.view.removeFromSuperview()
        // The main window sizes pages by frame; undo the Auto Layout opt-in from layout(in:).
        tab.view.translatesAutoresizingMaskIntoConstraints = true
        let tabs = tabs
        let tab = tab
        // Captured now: closing the window below may release this controller.
        let onMovedToSpace = onMovedToSpace
        Task {
            // Raise the main window only once the new tab exists and is active.
            guard await tabs.adopt(tab, into: space) != nil else { return }
            onMovedToSpace?()
        }
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        stateTask?.cancel()
        if !adopted { archiveAndClose() }
        onClose?(self)
    }

    /// Closing keeps the page findable in the archive, like closing a Today tab.
    private func archiveAndClose() {
        let url = pageURL
        let title = tab.state.title
        tab.close()
        guard let url, let space = tabs.activeSpaceID else { return }
        let store = tabs.store
        Task {
            guard let item = try? await store.createTab(in: space, url: url.absoluteString, title: title) else { return }
            _ = try? await store.archive(item.id, reason: .closed)
        }
    }
}

/// Handles ⌘O and ⌘W itself, before the main menu's Open File and Close Tab
/// (which would close the main window's active tab).
@MainActor
final class QuickWindowPanel: NSWindow {
    var onMoveToSpace: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The menu matches shortcuts with Caps Lock on, so this must too.
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "o":
                onMoveToSpace?()
                return true
            case "w":
                performClose(nil)
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The bar: domain (editable as an address field), copy, "Open in <Space>".
@MainActor
final class QuickWindowBar: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 38
    static let leadingInset: CGFloat = 80      // clear of the traffic lights
    static let trailingInset: CGFloat = 10
    static let spacing: CGFloat = 8
    /// The address field never gets narrower than this.
    static let minAddressWidth: CGFloat = 160
    /// "Open in <Space>" never gets wider than this; longer names are shortened.
    static let maxOpenInWidth: CGFloat = 260

    private let address = NSTextField()
    private let copy = NSButton()
    /// The label moves the page into the current space; the chevron lists the spaces.
    private let openIn = NSComboButton(title: "", menu: nil, target: nil, action: nil)
    private let openInMenu = NSMenu()
    /// The untruncated name of the current space; the button may show a shortened form.
    private var spaceName = "Space"
    /// Measures candidate titles. It is never added to a view, so it has the same chrome as `openIn`
    /// without being on screen.
    private let measuringButton = NSComboButton(title: "", menu: nil, target: nil, action: nil)
    var onCopy: (() -> Void)?
    var onOpenIn: ((SpaceID?) -> Void)?
    var onAddress: ((String) -> Void)?
    var spaces: () -> [Space] = { [] }
    var currentSpaceName: () -> String = { "Space" }
    private var url: URL?

    override init(frame: NSRect) {
        super.init(frame: frame)
        address.isBordered = false
        address.drawsBackground = false
        address.focusRingType = .none
        address.font = .systemFont(ofSize: 13, weight: .medium)
        address.placeholderString = "Search or enter address"
        address.delegate = self
        address.setAccessibilityLabel("Address")
        copy.image = NSImage(systemSymbolName: "link", accessibilityDescription: "Copy URL")
        copy.bezelStyle = .accessoryBarAction
        copy.isBordered = false
        copy.toolTip = "Copy URL"
        copy.target = self
        copy.action = #selector(copyClicked)
        openIn.style = .split
        openIn.controlSize = .small
        openIn.target = self
        openIn.action = #selector(openInCurrentClicked)
        openIn.menu = openInMenu
        openIn.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        // Give way when the window is dragged narrower instead of holding it wide.
        openIn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        measuringButton.style = .split
        measuringButton.controlSize = .small
        openInMenu.delegate = self
        let stack = NSStackView(views: [address, copy, openIn])
        stack.orientation = .horizontal
        stack.spacing = Self.spacing
        stack.edgeInsets = NSEdgeInsets(top: 0, left: Self.leadingInset, bottom: 0, right: Self.trailingInset)
        stack.translatesAutoresizingMaskIntoConstraints = false
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(stack)
        // Above the window drag priority (510), so this sets the window's real minimum width.
        let addressMinWidth = address.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minAddressWidth)
        addressMinWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            addressMinWidth,
            openIn.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxOpenInWidth),
        ])
        updateSpaces()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(url: URL?, title: String) {
        self.url = url
        guard window?.firstResponder !== address.currentEditor() else { return }
        address.stringValue = url?.host() ?? ""
        address.toolTip = url?.absoluteString
    }

    func focusAddress() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            window?.makeFirstResponder(address)
        }
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        if let url { address.stringValue = url.absoluteString }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(insertNewline(_:)) {
            onAddress?(address.stringValue)
            return true
        }
        if selector == #selector(cancelOperation(_:)) {
            address.stringValue = url?.host() ?? ""
            window?.makeFirstResponder(nil)
            return true
        }
        return false
    }

    @objc private func copyClicked() { onCopy?() }

    @objc private func openInCurrentClicked() { onOpenIn?(nil) }

    @objc private func openInClicked(_ sender: NSMenuItem) {
        onOpenIn?(sender.representedObject as? SpaceID)
    }

    /// Refreshes the button's title and menu from the current spaces.
    func updateSpaces() {
        spaceName = currentSpaceName()
        fitOpenInTitle(barWidth: bounds.width)
        rebuildMenu()
    }

    // Refit here rather than in `layout()`: changing the title invalidates the button's intrinsic
    // size, which during a layout pass can make layout recurse. This runs before the subview layout.
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { fitOpenInTitle(barWidth: newSize.width) }
    }

    /// The widest the button may be at a bar width of `barWidth`.
    private func openInBudget(forBarWidth barWidth: CGFloat) -> CGFloat {
        let fixed = Self.leadingInset + Self.trailingInset + Self.spacing * 2
            + copy.intrinsicContentSize.width + Self.minAddressWidth
        return min(Self.maxOpenInWidth, barWidth - fixed)
    }

    /// Shows "Open in <space>" shortened with "…" so the button fits its width budget.
    private func fitOpenInTitle(barWidth: CGFloat) {
        let full = "Open in \(spaceName)"
        let fitted: String
        if barWidth <= 0 {
            fitted = full   // not laid out yet; the first real frame refits
        } else {
            fitted = fittedTitle(full: full, budget: openInBudget(forBarWidth: barWidth))
        }
        if openIn.title != fitted { openIn.title = fitted }
        openIn.toolTip = fitted == full ? nil : full
        openIn.setAccessibilityLabel(full)
    }

    private func titleWidth(_ title: String) -> CGFloat {
        measuringButton.title = title
        return measuringButton.intrinsicContentSize.width
    }

    private func fittedTitle(full: String, budget: CGFloat) -> String {
        if titleWidth(full) <= budget { return full }
        let shortest = "Open in…"
        let characters = Array(spaceName)   // Characters, so grapheme clusters are never split
        var low = 0
        var high = characters.count - 1
        var best = shortest
        while low <= high {
            let middle = (low + high) / 2
            let prefix = String(characters[0..<middle]).trimmingCharacters(in: .whitespaces)
            let candidate = prefix.isEmpty ? shortest : "Open in \(prefix)…"
            if titleWidth(candidate) <= budget {
                best = candidate
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return best
    }

    fileprivate func rebuildMenu() {
        openInMenu.removeAllItems()
        let current = NSMenuItem(title: "Open in \(currentSpaceName())", action: #selector(openInClicked(_:)),
                                 keyEquivalent: "o")
        current.target = self
        openInMenu.addItem(current)
        let others = spaces()
        if !others.isEmpty { openInMenu.addItem(.separator()) }
        for space in others {
            let item = NSMenuItem(title: space.name, action: #selector(openInClicked(_:)), keyEquivalent: "")
            item.representedObject = space.id
            item.target = self
            openInMenu.addItem(item)
        }
    }
}

extension QuickWindowBar: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) { rebuildMenu() }
}
