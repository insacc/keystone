import AppKit
import DesignSystem

/// The browser window.
///
/// Hidden title bar with a full-size content view, so the traffic lights sit on
/// top of the sidebar. Phase 0 shows a placeholder sidebar and an empty content
/// area; Phase 3 replaces the content with the TabManager-driven layout.
@MainActor
public final class MainWindowController: NSWindowController {
    public init() {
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
        window.contentViewController = PlaceholderRootViewController()
        window.setContentSize(Metrics.defaultWindowSize)
        window.center()
        window.setFrameAutosaveName("KeystoneMainWindow")
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// Sidebar on the left (fixed width, vibrant, under the traffic lights) and an
/// empty content area on the right.
@MainActor
final class PlaceholderRootViewController: NSViewController {
    override func loadView() {
        // The window adopts this view's size when it becomes the content view
        // controller, so give it a real frame; the minimum-size constraints keep
        // Auto Layout from collapsing the window to the fitting size.
        let root = NSView(frame: NSRect(origin: .zero, size: Metrics.defaultWindowSize))

        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        sidebar.state = .followsWindowActiveState
        sidebar.setAccessibilityIdentifier("sidebar")

        let separator = NSBox()
        separator.boxType = .separator

        let content = ContentPlaceholderView()
        content.setAccessibilityIdentifier("content")

        for view in [sidebar, separator, content] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: Metrics.minimumWindowSize.width),
            root.heightAnchor.constraint(greaterThanOrEqualToConstant: Metrics.minimumWindowSize.height),

            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: Metrics.sidebarWidth),

            separator.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            separator.topAnchor.constraint(equalTo: root.topAnchor),
            separator.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),

            content.leadingAnchor.constraint(equalTo: separator.trailingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        view = root
    }
}

/// Opaque fill where web content will be hosted.
@MainActor
final class ContentPlaceholderView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.contentBackground.setFill()
        dirtyRect.fill()
    }
}
