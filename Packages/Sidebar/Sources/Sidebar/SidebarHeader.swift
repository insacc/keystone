import AppKit
import AppShell
import DesignSystem
import EngineKit
import SwiftUI

/// Traffic-light row with the sidebar toggle and back/forward/reload (stop while loading), then the URL bar.
struct SidebarHeader: View {
    let tabs: TabManager
    let address: AddressBarModel
    var accessories = URLBarAccessoryRegistry()
    var onToggleSidebar: () -> Void = {}
    var onOpenLocation: () -> Bool = { false }
    var onSearch: () -> Void = {}
    /// The window it sits in; nil follows the focused one.
    var session: WindowSession?
    private var windowSession: WindowSession { session ?? tabs.currentSession }

    /// Room for the window's close/minimise/zoom buttons, which share this row.
    static let windowButtonsWidth: CGFloat = 68
    /// Point size of the toggle and navigation glyphs: one size so they share a baseline and weight.
    static let navGlyphSize: CGFloat = 13
    /// A nav button that can't act is the same glyph in the same colour, only fainter.
    private static let disabledOpacity = 0.35
    /// Centres the buttons on the window's own buttons, 16 pt below the window's top.
    static let buttonRowHeight: CGFloat = 32
    /// Gap before each button: the full 6 pt when there is room, 2 pt in the narrowest sidebar.
    static let buttonGap: ClosedRange<CGFloat> = 2...6
    /// Height of the URL bar row, the last row of the header: as tall as a tab row
    /// (`SidebarOutline.rowHeight`, which is main-actor isolated, so repeated here).
    nonisolated static let urlBarHeight: CGFloat = 36

    /// The URL bar row's rect, given the header's rect in a top-left-origin space.
    nonisolated static func urlBarRect(inHeader header: CGRect) -> CGRect {
        CGRect(x: header.minX, y: header.maxY - urlBarHeight, width: header.width, height: urlBarHeight)
    }

    /// Whether the active tab is loading: Reload becomes Stop.
    private var isLoading: Bool { activeState?.isLoading == true }

    var body: some View {
        VStack(spacing: 10) {
            // One row with the window buttons, like Arc: toggle and the nav arrows
            // clustered at the left, next to the traffic lights.
            HStack(spacing: 0) {
                Spacer().frame(width: Self.windowButtonsWidth)
                buttonGap
                navButton("sidebar.left", "Toggle Sidebar", enabled: true, action: onToggleSidebar)
                buttonGap
                navState(BackButton(tabs: tabs), enabled: activeState?.canGoBack == true)
                buttonGap
                navButton("arrow.right", "Forward", enabled: activeState?.canGoForward == true) {
                    Self.navigate(.forward, in: tabs)
                }
                buttonGap
                reloadButton
                Spacer(minLength: 0)
            }
            .frame(height: Self.buttonRowHeight)
            // The row is the window's title bar: drag to move, double-click to zoom.
            .background(WindowDragArea())
            HStack(spacing: 6) {
                // Leading search glyph, like Arc's address field: opens the command bar.
                ChromeIconButton("magnifyingglass", label: "Search or Enter URL",
                                 size: CGSize(width: 22, height: 22), pointSize: 12, action: onSearch)
                    .foregroundStyle(.secondary)
                ForEach(accessories.accessories(in: .leading)) { $0.makeView() }
                URLBar(tabs: tabs, state: windowSession.activeTabState, address: address, onOpenLocation: onOpenLocation)
                ForEach(accessories.accessories(in: .trailing)) { $0.makeView() }
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .frame(height: Self.urlBarHeight)
            .background(RoundedRectangle.continuous(CornerRadius.row).fill(Color.primary.opacity(0.07)))
        }
        // With the sidebar's 10 pt section spacing: 14 pt below the URL bar, as above it.
        .padding(.bottom, 4)
    }

    /// Reload, or Stop while the active tab loads. `xmark` is drawn 1pt smaller:
    /// at the same size it looks bigger than the arrows.
    private var reloadButton: some View {
        let loading = isLoading
        // Nothing to reload on a tab with no page (a new tab, or no active tab). Stop
        // stays enabled while loading even before the URL commits: the first load in a
        // new tab sets `url` only when CEF reports the address, which a slow server delays.
        return navButton(loading ? "xmark" : "arrow.clockwise",
                         loading ? "Stop" : "Reload",
                         enabled: loading || activeState?.url != nil,
                         pointSize: loading ? Self.navGlyphSize - 1 : Self.navGlyphSize) {
            // Read when clicked, not when built: a click does what the icon shows now.
            if isLoading { tabs.activeTab?.stop() } else { tabs.activeTab?.reload() }
        }
        .contentTransition(.symbolEffect(.replace))
        .animation(Interaction.animation, value: loading)
    }

    private var buttonGap: some View {
        Spacer(minLength: 0).frame(minWidth: Self.buttonGap.lowerBound, maxWidth: Self.buttonGap.upperBound)
    }

    /// The window's active tab's state from `tabStates`, which is observed; `activeTab.state`
    /// is not, so reading that would leave the header on the state it first saw.
    /// Nil while the page is in another window: the buttons have nothing to act on here.
    var activeState: TabState? { windowSession.isShownElsewhere ? nil : windowSession.activeTabState }

    /// Secondary like the search glyph and the sidebar's `ChromeButton`s, Back among them.
    private func navButton(_ symbol: String, _ label: String, enabled: Bool,
                           pointSize: CGFloat = SidebarHeader.navGlyphSize,
                           action: @escaping () -> Void) -> some View {
        navState(ChromeIconButton(symbol, label: label, pointSize: pointSize, action: action)
            .foregroundStyle(.secondary), enabled: enabled)
    }

    /// Moves through the active tab's history; with ⌘ held, opens that page in another tab instead.
    /// The modifiers are read before the task starts: ⌘ may be released by the time it runs.
    static func navigate(_ direction: HistoryDirection, in tabs: TabManager) {
        guard let tab = tabs.activeTab else { return }
        if NSEvent.modifierFlags.contains(.command) {
            Task { await tabs.openHistoryPage(direction, of: tab) }
            return
        }
        switch direction {
        case .back: tab.goBack()
        case .forward: tab.goForward()
        }
    }

    /// Dims and disables a nav button the same way whether it is SwiftUI or AppKit (`BackButton`).
    private func navState(_ button: some View, enabled: Bool) -> some View {
        button
            .opacity(enabled ? 1 : Self.disabledOpacity)
            .disabled(!enabled)
    }
}

/// Rounded field showing the domain; clicking opens the command bar, or edits the full URL in place without one.
struct URLBar: NSViewRepresentable {
    let tabs: TabManager
    /// Passed as a value, so a navigation in the same tab updates the field.
    let state: TabState?
    let address: AddressBarModel
    var onOpenLocation: () -> Bool = { false }

    func makeNSView(context: Context) -> URLField {
        let field = URLField()
        field.onSubmit = { text, newTab in Task { await tabs.navigate(text, newTab: newTab) } }
        field.onOpenLocation = onOpenLocation
        return field
    }

    func updateNSView(_ field: URLField, context: Context) {
        field.currentURL = state?.url
        field.isLoading = state?.isLoading ?? false
        field.address = address
        if field.handledFocusRequest != address.focusRequest {
            field.handledFocusRequest = address.focusRequest
            field.beginEditing(newTab: address.opensNewTab)
        }
    }
}

/// The URL bar's AppKit field.
@MainActor
final class URLField: NSTextField, NSTextFieldDelegate {
    var onSubmit: ((String, Bool) -> Void)?
    /// A click opens the command bar, which lists history and web matches.
    /// Returns false when nothing handled it; the field then edits in place.
    var onOpenLocation: (() -> Bool)?
    weak var address: AddressBarModel?
    var handledFocusRequest = 0
    var isLoading = false
    var currentURL: URL? {
        didSet { if !isEditing { showDomain() } }
    }
    private(set) var isEditing = false
    private var opensNewTab = false

    init() {
        super.init(frame: .zero)
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 13)
        setScrollsText(false)
        placeholderString = "Search or Enter URL\u{2026}"
        delegate = self
        // The rounded background is drawn by SidebarHeader around the field and its accessories.
        setAccessibilityIdentifier("url-bar")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// What the field shows when not editing.
    nonisolated static func displayText(for url: URL?) -> String {
        guard let url else { return "" }
        if let host = url.host(), ["http", "https"].contains(url.scheme ?? "") {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return url.absoluteString
    }

    /// The domain ends with an ellipsis when it doesn't fit; the full URL scrolls while it is edited.
    /// `lineBreakMode` is set last when truncating: making the cell scrollable resets it to clipping.
    private func setScrollsText(_ scrolls: Bool) {
        cell?.isScrollable = scrolls
        if scrolls {
            cell?.wraps = false
        } else {
            lineBreakMode = .byTruncatingTail
        }
    }

    private func showDomain() {
        stringValue = Self.displayText(for: currentURL)
        alignment = .left  // Arc keeps the address left-aligned next to the search glyph
        textColor = .secondaryLabelColor
    }

    /// Focus only on request (a click, ⌘L): otherwise the window makes this field
    /// its first responder when it opens, and it shows the full URL instead of the domain.
    private var focusRequested = false

    override var acceptsFirstResponder: Bool { focusRequested }

    override func mouseDown(with event: NSEvent) {
        if onOpenLocation?() == true { return }
        focusRequested = true
        super.mouseDown(with: event)
    }

    /// Takes focus with the full URL selected (or empty for a new tab).
    func beginEditing(newTab: Bool) {
        opensNewTab = newTab
        focusRequested = true
        window?.makeFirstResponder(self)
        stringValue = newTab ? "" : (currentURL?.absoluteString ?? "")
        currentEditor()?.selectAll(nil)
    }

    override func becomeFirstResponder() -> Bool {
        guard focusRequested else { return false }
        // Before `super`, which sets up the field editor from the cell's settings.
        setScrollsText(true)
        let accepted = super.becomeFirstResponder()
        if accepted {
            isEditing = true
            alignment = .left
            textColor = .labelColor
            if !opensNewTab { stringValue = currentURL?.absoluteString ?? "" }
            DispatchQueue.main.async { [weak self] in self?.currentEditor()?.selectAll(nil) }
        } else {
            setScrollsText(false)
        }
        return accepted
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = stringValue
            let newTab = opensNewTab
            finishEditing()
            if !text.trimmingCharacters(in: .whitespaces).isEmpty { onSubmit?(text, newTab) }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finishEditing()
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if isEditing { finishEditing() }
    }

    private func finishEditing() {
        isEditing = false
        focusRequested = false
        opensNewTab = false
        address?.opensNewTab = false
        window?.makeFirstResponder(nil)
        setScrollsText(false)
        showDomain()
    }
}
