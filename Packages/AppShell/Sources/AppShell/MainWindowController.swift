import AppKit
import BrowserCore
import DesignSystem
import EngineKit
import SwiftUI

/// A browser window: hidden title bar over a full-size content view, a
/// resizable sidebar (200-400 pt, remembered) and the floating page on the right.
/// It draws its own `session`; the primary session's window is the one remembered.
@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate {
    public static let sidebarWidthRange: ClosedRange<CGFloat> = 200...400

    /// How far a new window sits right of and below the one it was opened from.
    static let cascadeOffset: CGFloat = 22

    let root: RootSplitViewController
    private weak var shell: Shell?
    /// What this window shows (nil: a window without a shell, in tests and previews).
    public private(set) var session: WindowSession?
    /// The sidebar was hidden when the Library opened; hide it again after.
    private var hidesSidebarAfterLibrary = false

    /// A window for `shell` showing `session` (the focused one by default). The primary
    /// session's window gets the saved frame and sidebar width; others follow the focused window.
    public convenience init(shell: Shell, session: WindowSession? = nil) {
        let session = session ?? shell.tabManager.currentSession
        let state = shell.tabManager.windowStateSnapshot
        let isPrimary = session === shell.tabManager.primarySession
        let opener = isPrimary ? nil : shell.windowController
        let sidebar = shell.registry.sidebarContent.makeContent?(shell, session)
            ?? NSHostingView(rootView: SidebarView(tabs: shell.tabManager, session: session, address: shell.addressBar,
                                                   sections: shell.registry.sidebarSections))
        let width = isPrimary ? CGFloat(state.sidebarWidth) : opener?.rememberedSidebarWidth ?? Metrics.sidebarWidth
        self.init(sidebarContent: sidebar, sidebarWidth: width)
        self.session = session
        self.shell = shell
        if isPrimary {
            restoreFrame(state.frame)
        } else if let window = opener?.window {
            let screen = window.screen ?? NSScreen.main
            self.window?.setFrame(Self.cascadedFrame(from: window.frame, within: screen?.visibleFrame), display: false)
        }
        shell.attachOverlays(to: self)
        root.page.onReload = { [weak session] in session?.activeTab?.reload() }
        root.onSidebarResize = { [weak self] width in
            self?.saveGeometry(frame: nil, sidebarWidth: Double(width))
        }
        root.page.onLeftEdgeHover = { [weak self] in self?.revealSidebar() }
        observeTabs()
        observeLibrary()
    }

    // MARK: Geometry

    /// The sidebar's own width, also while it is hidden or widened for the Library.
    var rememberedSidebarWidth: CGFloat { root.isWidened ? root.expandedWidth : root.sidebarWidth }

    private func restoreFrame(_ frame: WindowState.Rect?) {
        guard let frame else { return }
        let rect = NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
        if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) {
            window?.setFrame(rect, display: false)
        }
    }

    /// `frame` moved right and down by `cascadeOffset`, kept inside the screen's visible area.
    static func cascadedFrame(from frame: NSRect, within visible: NSRect?) -> NSRect {
        var result = frame.offsetBy(dx: cascadeOffset, dy: -cascadeOffset)
        guard let visible else { return result }
        result.size.width = min(result.width, visible.width)
        result.size.height = min(result.height, visible.height)
        result.origin.x = min(max(result.minX, visible.minX), visible.maxX - result.width)
        result.origin.y = min(max(result.minY, visible.minY), visible.maxY - result.height)
        return result
    }

    /// Only the primary window is remembered.
    private func saveGeometry(frame: NSRect?, sidebarWidth: Double?) {
        guard let shell, session === shell.tabManager.primarySession else { return }
        shell.tabManager.updateWindowGeometry(frame: frame, sidebarWidth: sidebarWidth)
    }

    /// Commands act on this window's session.
    private var isCurrent: Bool { session != nil && session === shell?.tabManager.currentSession }

    // MARK: Library

    /// Follows the Library opening and closing.
    private func observeLibrary() {
        guard let library = shell?.registry.library else { return }
        // It opens in the focused window only.
        let presented = withObservationTracking {
            let isCurrent = isCurrent
            return library.isPresented && isCurrent
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeLibrary() }
        }
        libraryPresentationChanged(presented)
    }

    private func libraryPresentationChanged(_ presented: Bool) {
        if presented {
            if isSidebarHidden {
                setSidebarHidden(false, animated: false)
                hidesSidebarAfterLibrary = true
            }
            root.setWidened(true)
        } else {
            root.setWidened(false)
            if hidesSidebarAfterLibrary {
                hidesSidebarAfterLibrary = false
                setSidebarHidden(true)
            }
        }
    }

    // MARK: Hiding the sidebar

    static let peekOverlayID = "appshell.sidebar-peek"

    /// The sidebar's content view (features may track gestures over it or animate it).
    public var sidebarContentView: NSView { root.sidebarContentView }

    /// Whether the sidebar is collapsed (the page fills the window).
    public var isSidebarHidden: Bool { root.isSidebarCollapsed }

    /// Collapses or restores the sidebar.
    public func setSidebarHidden(_ hidden: Bool, animated: Bool = true) {
        guard hidden != isSidebarHidden else { return }
        if hidden {
            // The Library closes with the sidebar (⌘S, full-screen pages).
            hidesSidebarAfterLibrary = false
            root.setWidened(false)
            shell?.registry.library.close()
        }
        endReveal()
        root.setSidebarCollapsed(hidden, animated: animated)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window?.standardWindowButton(kind)?.isHidden = hidden
        }
        root.page.watchesLeftEdge = hidden
    }

    /// While hidden: slides the sidebar in over the page until the pointer moves away
    /// (overshooting past the left edge keeps it open).
    func revealSidebar() {
        guard isSidebarHidden, isCurrent, let shell, !shell.overlays.isShowing(Self.peekOverlayID),
              let content = window?.contentView else { return }
        let view = root.detachSidebarContent()
        let container = PeekContainerView(content: view) { [weak self] in self?.endReveal() }
        let width = root.sidebarWidth
        shell.overlays.showView(Self.peekOverlayID, view: container,
                                at: .window(CGRect(x: 4, y: 4, width: width, height: content.bounds.height - 8)),
                                options: .init(takesFocus: true, dismissOnOutsideClick: true, cornerRadius: CornerRadius.card),
                                onDismiss: { [weak self] in self?.reattachSidebar() })
        container.slideIn()
    }

    private func endReveal() {
        shell?.overlays.hide(Self.peekOverlayID)
    }

    private func reattachSidebar() {
        root.reattachSidebarContent()
    }

    /// A window with arbitrary sidebar content (tests, previews).
    public init(sidebarContent: NSView = NSView(), sidebarWidth: CGFloat = Metrics.sidebarWidth) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Metrics.defaultWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Keystone"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = Metrics.minimumWindowSize
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed  // never merged into native window tabs
        let width = min(max(sidebarWidth, Self.sidebarWidthRange.lowerBound), Self.sidebarWidthRange.upperBound)
        root = RootSplitViewController(sidebarContent: sidebarContent, sidebarWidth: width)
        window.contentViewController = root
        window.setContentSize(Metrics.defaultWindowSize)
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Keeps the page area in step with this window's session.
    private func observeTabs() {
        guard let shell, let session else { return }
        let tabs = shell.tabManager
        withObservationTracking {
            let tab = session.activeTab
            let id = session.activeItemID
            let crashed = id.flatMap { tabs.tabStates[$0]?.isCrashed } ?? false
            if session.isShownElsewhere, id != nil {
                root.page.showElsewhere { [weak self] in self?.showHere() }
            } else if let id, let custom = tabs.reading(session, { shell.registry.pageContent?(id) }) {
                root.page.show(custom, crashed: false)
            } else {
                root.page.show(tab?.view, crashed: crashed)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeTabs() }
        }
    }

    /// Brings the selected tab's page back from the window showing it.
    private func showHere() {
        guard let shell, let session, let id = session.activeItemID else { return }
        shell.windowBecameKey(self)
        Task { await shell.tabManager.activate(id, in: session) }
    }

    public func windowDidBecomeKey(_ notification: Notification) { shell?.windowBecameKey(self) }

    public func windowDidResize(_ notification: Notification) { saveFrame() }
    public func windowDidMove(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        guard let frame = window?.frame else { return }
        saveGeometry(frame: frame, sidebarWidth: nil)
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        shell?.windowShouldClose(self) ?? true
    }

    public func windowWillClose(_ notification: Notification) {
        shell?.windowWillClose(self)
        // The tabs live on: their page must not stay in a window that goes away.
        root.page.show(nil, crashed: false)
    }
}

/// The split between sidebar and page: no visible line, since both sit on one
/// themed surface. The divider stays draggable.
@MainActor
final class ChromeSplitView: NSSplitView {
    override var dividerColor: NSColor { .clear }
}

/// Sidebar | page split.
@MainActor
final class RootSplitViewController: NSSplitViewController {
    let sidebarContainer = NSVisualEffectView()
    let page = PageContainerView()
    var onSidebarResize: ((CGFloat) -> Void)?
    private let initialWidth: CGFloat
    private let sidebarContent: NSView
    private(set) var expandedWidth: CGFloat
    private var sidebarItem: NSSplitViewItem { splitViewItems[0] }
    /// The sidebar is at the Library's width.
    private(set) var isWidened = false

    init(sidebarContent: NSView, sidebarWidth: CGFloat) {
        initialWidth = sidebarWidth
        expandedWidth = sidebarWidth
        self.sidebarContent = sidebarContent
        super.init(nibName: nil, bundle: nil)
        let chromeSplit = ChromeSplitView()
        chromeSplit.isVertical = true  // side by side, like the controller's own default
        chromeSplit.dividerStyle = .thin
        splitView = chromeSplit
        sidebarContainer.material = .sidebar
        sidebarContainer.blendingMode = .behindWindow
        sidebarContainer.state = .followsWindowActiveState
        sidebarContainer.setAccessibilityIdentifier("sidebar")
        // The space's theme tints the translucent material (Phase 13).
        let sidebarTheme = ThemedBackgroundView(frame: sidebarContainer.bounds)
        sidebarContainer.addSubview(sidebarTheme)
        sidebarContent.frame = sidebarContainer.bounds
        sidebarContent.autoresizingMask = [.width, .height]
        sidebarContainer.addSubview(sidebarContent)
        page.setAccessibilityIdentifier("content")

        let sidebarController = NSViewController()
        sidebarContainer.frame = NSRect(x: 0, y: 0, width: sidebarWidth, height: Metrics.defaultWindowSize.height)
        sidebarController.view = sidebarContainer
        let sidebarItem = NSSplitViewItem(viewController: sidebarController)
        sidebarItem.minimumThickness = MainWindowController.sidebarWidthRange.lowerBound
        sidebarItem.maximumThickness = MainWindowController.sidebarWidthRange.upperBound
        sidebarItem.holdingPriority = NSLayoutConstraint.Priority(260)
        // Only ⌘S collapses the sidebar (setSidebarCollapsed); a divider drag stops at the minimum width.
        sidebarItem.canCollapse = false
        sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        addSplitViewItem(sidebarItem)

        let pageController = NSViewController()
        page.frame = NSRect(x: 0, y: 0, width: Metrics.defaultWindowSize.width - sidebarWidth,
                            height: Metrics.defaultWindowSize.height)
        pageController.view = page
        let pageItem = NSSplitViewItem(viewController: pageController)
        pageItem.minimumThickness = 300
        addSplitViewItem(pageItem)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.dividerStyle = .thin
        // A real frame so the window does not collapse to the fitting size.
        view.frame = NSRect(origin: .zero, size: Metrics.defaultWindowSize)
        splitView.setPosition(initialWidth, ofDividerAt: 0)
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        // Only user drags change the remembered width, not window resizes or the Library.
        guard !isWidened, notification.userInfo?["NSSplitViewDividerIndex"] != nil, !sidebarItem.isCollapsed,
              sidebarContainer.frame.width >= MainWindowController.sidebarWidthRange.lowerBound else { return }
        expandedWidth = sidebarContainer.frame.width
        onSidebarResize?(expandedWidth)
    }

    /// The sidebar's width when shown (also while collapsed).
    var sidebarWidth: CGFloat { sidebarItem.isCollapsed ? expandedWidth : sidebarContainer.frame.width }

    var isSidebarCollapsed: Bool { sidebarItem.isCollapsed }

    /// Makes room for the Library, or goes back to the remembered sidebar width.
    /// Not animated: every frame would resize the Chromium view.
    func setWidened(_ widened: Bool) {
        guard widened != isWidened else { return }
        if widened {
            isWidened = true
            sidebarItem.maximumThickness = Metrics.libraryWidth
            sidebarItem.minimumThickness = Metrics.libraryMinimumWidth
            let available = splitView.bounds.width - splitViewItems[1].minimumThickness - splitView.dividerThickness
            splitView.setPosition(min(Metrics.libraryWidth, available), ofDividerAt: 0)
        } else {
            sidebarItem.minimumThickness = MainWindowController.sidebarWidthRange.lowerBound
            sidebarItem.maximumThickness = MainWindowController.sidebarWidthRange.upperBound
            splitView.setPosition(expandedWidth, ofDividerAt: 0)
            splitView.layoutSubtreeIfNeeded()
            isWidened = false
        }
    }

    func setSidebarCollapsed(_ collapsed: Bool, animated: Bool) {
        if !sidebarItem.isCollapsed { expandedWidth = sidebarContainer.frame.width }
        // Collapsible only while hidden or hiding, so a drag past the minimum cannot collapse it.
        if collapsed { sidebarItem.canCollapse = true }
        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.15
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.1, 0.4, 1)  // light spring
                context.allowsImplicitAnimation = true
                sidebarItem.animator().isCollapsed = collapsed
            }, completionHandler: {
                Task { @MainActor [weak self] in self?.lockSidebarIfExpanded() }
            })
        } else {
            sidebarItem.isCollapsed = collapsed
            lockSidebarIfExpanded()
        }
    }

    /// Once the sidebar is shown again, a drag may no longer collapse it.
    private func lockSidebarIfExpanded() {
        if !sidebarItem.isCollapsed { sidebarItem.canCollapse = false }
    }

    /// Takes the sidebar content out of the window (for the hover panel).
    var sidebarContentView: NSView { sidebarContent }

    func detachSidebarContent() -> NSView {
        sidebarContent.removeFromSuperview()
        return sidebarContent
    }

    /// Puts the sidebar content back into the window.
    func reattachSidebarContent() {
        guard sidebarContent.superview !== sidebarContainer else { return }
        sidebarContent.removeFromSuperview()
        sidebarContent.frame = sidebarContainer.bounds
        sidebarContent.autoresizingMask = [.width, .height]
        sidebarContainer.addSubview(sidebarContent)
    }

    /// The page rect in the window's content view coordinates.
    var pageFrameInWindow: NSRect {
        page.convert(page.pageFrame, to: view)
    }
}
