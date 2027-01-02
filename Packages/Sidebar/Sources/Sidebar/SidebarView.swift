import AppKit
import AppShell
import BrowserCore
import SwiftUI

/// The whole sidebar: header and URL bar, favorites, the Pinned/Today outline,
/// and the bottom bar. One instance per window; AppShell moves it into the
/// hover-reveal panel while the sidebar is hidden. While the Library is open it
/// takes the place of all of them. It draws its window's session; clicks act through
/// TabManager, on the focused window (this one, by then).
@MainActor
public final class SidebarContainerView: NSView {
    /// Leading and trailing inset of every section; also the tab list's scroller gutter.
    private static let sideInset: CGFloat = 10
    let outline: SidebarOutline
    let favorites = FavoritesModel()
    let glance: FavoriteGlanceModel
    let preview: FavoritePreviewController
    private weak var shell: Shell?
    private let session: WindowSession
    private var observing = false
    private var stack = NSStackView()
    private let scroll: SidebarScrollView
    private(set) var libraryView: LibraryHostingView?
    /// What was on screen at the last change; the Library closes when it moves on.
    private var lastActive: (item: SidebarItemID?, space: SpaceID?)

    /// `session` is the window's (the focused one's by default).
    init(shell: Shell, session: WindowSession? = nil, liveFolders: LiveFolderController? = nil) {
        let session = session ?? shell.tabManager.currentSession
        self.shell = shell
        self.session = session
        let actions = SidebarActions(tabs: shell.tabManager)
        outline = SidebarOutline(actions: actions)
        outline.session = session
        glance = FavoriteGlanceModel()
        preview = FavoritePreviewController(glance: glance, actions: actions, session: session)
        scroll = SidebarScrollView(trailingGutter: Self.sideInset)
        lastActive = (session.activeItemID, session.activeSpaceID)
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        let address = shell.addressBar
        // "tab.new" is the command bar when installed (AppShell's fallback focuses the URL bar).
        let commands = shell.registry.commands
        let newTab = { if !commands.perform("tab.new") { address.focus(newTab: true) } }
        outline.onNewTab = newTab
        outline.menuRegistry = shell.registry.sidebarItemMenu
        outline.liveFolders = liveFolders
        actions.onLeaveLiveFolder = { [weak liveFolders] key, folder in await liveFolders?.dismiss(key, in: folder) }

        let header = makeHeader(shell)
        let grid = makeFavoritesGrid(shell: shell, actions: actions)
        grid.isHidden = shell.isIncognito  // the stack leaves hidden sections out
        let bottom = NSHostingView(rootView: SidebarBottomBar(registry: shell.registry, tabs: shell.tabManager,
                                                              actions: actions, onNewTab: newTab, session: session))
        let top = NSHostingView(rootView: SectionsView(registry: shell.registry.sidebarSections, placement: .top,
                                                       session: session))
        let lower = NSHostingView(rootView: SectionsView(registry: shell.registry.sidebarSections, placement: .bottom,
                                                         session: session))

        scroll.documentView = outline.outlineView
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // Holds the tab list's place in the stack; the scroll view itself reaches
        // the sidebar's trailing edge so its scroller sits in the gutter.
        let tabsSlot = NSView()

        let spaceTitle = NSHostingView(rootView: SpaceTitle(tabs: shell.tabManager, session: session))

        let stack = NSStackView(views: [header, grid, top, spaceTitle, tabsSlot, lower, bottom])
        self.stack = stack
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 0, left: Self.sideInset, bottom: 8, right: Self.sideInset)
        stack.setCustomSpacing(2, after: spaceTitle)
        Self.configureVerticalPriorities(for: [header, grid, top, spaceTitle, lower, bottom], tabsSlot: tabsSlot)
        fill(with: stack)
        Self.stretchSections(of: stack)
        installTabList(scroll, in: tabsSlot)
        setAccessibilityIdentifier("sidebar-content")
        favorites.start(shell.tabManager.store)
        glance.start(tabs: shell.tabManager, session: session, favorites: favorites)
        startObserving()
        observeLibrary()
        observeCurrentWindow(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static func configureVerticalPriorities(for sections: [NSView], tabsSlot: NSView) {
        for view in sections {
            view.setContentHuggingPriority(.required, for: .vertical)
            view.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        tabsSlot.setContentHuggingPriority(.defaultLow, for: .vertical)
        tabsSlot.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }

    /// Adds `view` pinned to all four edges.
    private func fill(with view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func makeHeader(_ shell: Shell) -> NSHostingView<SidebarHeader> {
        let commands = shell.registry.commands
        let header = NSHostingView(rootView: SidebarHeader(tabs: shell.tabManager, address: shell.addressBar,
                                                           accessories: shell.registry.urlBarAccessories,
                                                           onToggleSidebar: { commands.perform("sidebar.toggle") },
                                                           onOpenLocation: { Self.openLocation(commands) },
                                                           onSearch: { [weak self] in self?.openLocation() },
                                                           session: session))
        // The header's first row sits in the title bar beside the window buttons.
        header.safeAreaRegions = []
        return header
    }

    private func makeFavoritesGrid(shell: Shell, actions: SidebarActions) -> NSHostingView<FavoritesGrid> {
        let grid = NSHostingView(rootView: FavoritesGrid(model: favorites, tabs: shell.tabManager, actions: actions,
                                                         menuRegistry: shell.registry.sidebarItemMenu,
                                                         session: session, glance: glance, preview: preview))
        preview.gridHost = grid
        preview.container = self
        preview.overlays = shell.overlays
        return grid
    }

    /// The card beside a favorite belongs to the window the sidebar was in (it may be the reveal panel).
    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        preview.hide()
    }

    /// Lays the tab list over its slot in the stack, but out to the sidebar's
    /// trailing edge, so the scroller sits in the gutter beside the rows.
    private func installTabList(_ scroll: SidebarScrollView, in slot: NSView) {
        addSubview(scroll)
        outline.followScrolling(of: scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: slot.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    /// The URL bar's search icon: same as clicking the bar (the command bar drops down
    /// from it when installed).
    private func openLocation() {
        guard let shell else { return }
        // End inline editing first, or the URL bar keeps the typed text after navigating.
        if let window, window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
        if !Self.openLocation(shell.registry.commands) { shell.addressBar.focus(newTab: false) }
    }

    /// The command bar dropped down from the URL bar when installed, else AppShell's
    /// "address.focus". False when neither ran.
    private static func openLocation(_ commands: CommandRegistry) -> Bool {
        commands.perform("commandbar.location.sidebar") || commands.perform("address.focus")
    }

    /// The command bar drops down from the focused window's URL bar.
    private func observeCurrentWindow(_ header: NSView) {
        guard let shell else { return }
        let isCurrent = withObservationTracking {
            shell.tabManager.currentSession === session
        } onChange: { [weak self, weak header] in
            Task { @MainActor in
                guard let header else { return }
                self?.observeCurrentWindow(header)
            }
        }
        if isCurrent { setLocationAnchor(header, address: shell.addressBar) }
    }

    /// Tells the command bar where the URL bar is, so it drops down from it. Nil while the
    /// sidebar is in the hover-reveal panel, so the bar opens centred there.
    private func setLocationAnchor(_ header: NSView, address: AddressBarModel) {
        address.locationAnchor = { [weak self, weak header] in
            guard let header, let window = header.window, window === self?.shell?.overlays.window,
                  let content = window.contentView else { return nil }
            let rect = content.convert(header.bounds, from: header)
            let topLeft = content.isFlipped ? rect
                : CGRect(x: rect.minX, y: content.bounds.height - rect.maxY, width: rect.width, height: rect.height)
            return SidebarHeader.urlBarRect(inHeader: topLeft)
        }
    }

    /// Every section spans the sidebar. Without this a SwiftUI section keeps its
    /// ideal width and hugs the trailing edge (Favorites collapse to letters).
    private static func stretchSections(of stack: NSStackView) {
        let horizontalInsets = stack.edgeInsets.left + stack.edgeInsets.right
        for view in stack.arrangedSubviews {
            // NSHostingView's default also adds required min/max size constraints;
            // a SwiftUI max width would then cap the whole sidebar.
            (view as? NSHostingView<SidebarHeader>)?.sizingOptions = [.intrinsicContentSize]
            (view as? NSHostingView<FavoritesGrid>)?.sizingOptions = [.intrinsicContentSize]
            (view as? NSHostingView<SidebarBottomBar>)?.sizingOptions = [.intrinsicContentSize]
            (view as? NSHostingView<SectionsView>)?.sizingOptions = [.intrinsicContentSize]
            (view as? NSHostingView<SpaceTitle>)?.sizingOptions = [.intrinsicContentSize]
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -horizontalInsets).isActive = true
            // Their own ideal widths must stay weaker than the split view's holding
            // priority (260), or they pull the sidebar to their size.
            view.setContentHuggingPriority(.init(200), for: .horizontal)
            view.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        }
    }

    /// Keeps the outline in step with TabManager (contents, selection, tab states).
    private func startObserving() {
        guard let tabs = shell?.tabManager else { return }
        withObservationTracking {
            outline.apply(session.contents)
            _ = session.activeItemID
            _ = session.activeSpaceID
            _ = tabs.tabStates
        } onChange: { [weak self] in
            Task { @MainActor in self?.startObserving() }
        }
        closeLibraryIfActiveChanged(tabs)
    }

    // MARK: Library

    /// Showing another item or space (a restored tab, ⌘T, a space shortcut) ends browsing.
    private func closeLibraryIfActiveChanged(_ tabs: TabManager) {
        let active = (item: session.activeItemID, space: session.activeSpaceID)
        guard active != lastActive else { return }
        if active.space != lastActive.space { preview.hide() }
        lastActive = active
        // The Library is in the focused window; what others show does not matter to it.
        guard tabs.currentSession === session else { return }
        shell?.registry.library.close()
    }

    private func observeLibrary() {
        guard let shell else { return }
        let library = shell.registry.library
        let tabs = shell.tabManager
        // It opens in the focused window only.
        let presented = withObservationTracking {
            let isCurrent = tabs.currentSession === session
            return library.isPresented && isCurrent
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeLibrary() }
        }
        setLibraryShown(presented, library: library)
    }

    /// Swaps the normal sidebar for the Library, or back.
    private func setLibraryShown(_ shown: Bool, library: LibraryRegistry) {
        guard shown != (libraryView != nil) else { return }
        stack.isHidden = shown
        scroll.isHidden = shown
        if shown { preview.hide() }
        guard shown else {
            libraryView?.removeFromSuperview()
            libraryView = nil
            return
        }
        let view = LibraryHostingView(rootView: LibraryView(library: library))
        // Its top row sits in the title bar, and the split view alone sets its width.
        view.safeAreaRegions = []
        view.sizingOptions = []
        fill(with: view)
        libraryView = view
    }
}

/// Sections other modules add above or below the tabs.
private struct SectionsView: View {
    let registry: SidebarSectionRegistry
    let placement: SidebarSection.Placement
    let session: WindowSession

    var body: some View {
        VStack(spacing: 6) {
            ForEach(registry.sections(in: placement)) { $0.makeView() }
        }
        .environment(\.windowSession, session)
    }
}
