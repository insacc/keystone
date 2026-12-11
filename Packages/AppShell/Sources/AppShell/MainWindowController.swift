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

    /// A window for `shell`, with its saved frame and sidebar width.
    public convenience init(shell: Shell) {
        let state = shell.tabManager.windowStateSnapshot
        let sidebar = NSHostingView(rootView: SidebarView(tabs: shell.tabManager, address: shell.addressBar,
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
        observeTabs()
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
            root.page.show(tab?.view, crashed: crashed)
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

/// Sidebar | page split.
@MainActor
final class RootSplitViewController: NSSplitViewController {
    let sidebarContainer = NSVisualEffectView()
    let page = PageContainerView()
    var onSidebarResize: ((CGFloat) -> Void)?
    private let initialWidth: CGFloat

    init(sidebarContent: NSView, sidebarWidth: CGFloat) {
        initialWidth = sidebarWidth
        super.init(nibName: nil, bundle: nil)
        sidebarContainer.material = .sidebar
        sidebarContainer.blendingMode = .behindWindow
        sidebarContainer.state = .followsWindowActiveState
        sidebarContainer.setAccessibilityIdentifier("sidebar")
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
        sidebarItem.canCollapse = false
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
        // Only user drags change the remembered width, not window resizes.
        guard notification.userInfo?["NSSplitViewDividerIndex"] != nil else { return }
        onSidebarResize?(sidebarContainer.frame.width)
    }

    var sidebarWidth: CGFloat { sidebarContainer.frame.width }

    /// The page rect in the window's content view coordinates.
    var pageFrameInWindow: NSRect {
        page.convert(page.pageFrame, to: view)
    }
}
