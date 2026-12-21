import AppKit
import DesignSystem
import EngineKit
import SwiftUI

/// The browser window: hidden title bar over a full-size content view, a
/// resizable sidebar (200-400 pt, remembered) and the floating page on the right.
@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate {
    public static let sidebarWidthRange: ClosedRange<CGFloat> = 200...400

    let root: RootSplitViewController
    private weak var shell: Shell?
    /// The sidebar was hidden when the Library opened; hide it again after.
    private var hidesSidebarAfterLibrary = false

    /// A window for `shell`, with its saved frame and sidebar width.
    public convenience init(shell: Shell) {
        let state = shell.tabManager.windowStateSnapshot
        let sidebar = shell.registry.sidebarContent.makeContent?(shell)
            ?? NSHostingView(rootView: SidebarView(tabs: shell.tabManager, address: shell.addressBar,
                                                   sections: shell.registry.sidebarSections))
        self.init(sidebarContent: sidebar, sidebarWidth: CGFloat(state.sidebarWidth))
        self.shell = shell
        if let frame = state.frame {
            let rect = NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) {
                window?.setFrame(rect, display: false)
            }
        }
        shell.overlays.attach(to: window!) { [weak root] in root?.pageFrameInWindow ?? .zero }
        root.page.onReload = { [weak shell] in shell?.tabManager.activeTab?.reload() }
        root.onSidebarResize = { [weak shell] width in
            shell?.tabManager.updateWindowGeometry(frame: nil, sidebarWidth: Double(width))
        }
        root.page.onLeftEdgeHover = { [weak self] in self?.revealSidebar() }
        observeTabs()
        observeLibrary()
    }

    // MARK: Library

    /// Follows the Library opening and closing.
    private func observeLibrary() {
        guard let library = shell?.registry.library else { return }
        let presented = withObservationTracking {
            library.isPresented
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
        guard isSidebarHidden, let shell, !shell.overlays.isShowing(Self.peekOverlayID),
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

    /// Keeps the page area in step with TabManager.
    private func observeTabs() {
        guard let tabs = shell?.tabManager else { return }
        withObservationTracking {
            let tab = tabs.activeTab
            let crashed = tabs.activeItemID.flatMap { tabs.tabStates[$0]?.isCrashed } ?? false
            if let id = tabs.activeItemID, let custom = shell?.registry.pageContent?(id) {
                root.page.show(custom, crashed: false)
            } else {
                root.page.show(tab?.view, crashed: crashed)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeTabs() }
        }
    }

    public func windowDidResize(_ notification: Notification) { saveFrame() }
    public func windowDidMove(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        guard let frame = window?.frame else { return }
        shell?.tabManager.updateWindowGeometry(frame: frame, sidebarWidth: nil)
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        // One window for now: closing it quits (after saving).
        shell?.quit()
        return false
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
    private var expandedWidth: CGFloat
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
