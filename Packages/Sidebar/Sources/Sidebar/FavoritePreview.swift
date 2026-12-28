import AppKit
import AppShell
import BrowserCore
import DesignSystem
import Observation
import SwiftUI

/// Shows a card beside the sidebar while the pointer rests on a favorite. The card floats over
/// the page, so it is an overlay panel; it never takes keyboard focus.
@MainActor
final class FavoritePreviewController {
    static let overlayID = "sidebar.favoritePreview"
    /// Between the sidebar and the card, and between the card and the window's top and bottom.
    static let gap: CGFloat = 8

    weak var overlays: OverlayHost?
    /// The view the favorites grid is hosted in; tile frames are in its coordinates.
    weak var gridHost: NSView?
    /// The whole sidebar; the card sits to its right.
    weak var container: NSView?

    var openDelay: Duration = .milliseconds(500)
    var closeDelay: Duration = .milliseconds(200)
    /// Where each tile is, in the grid host's top-left-origin coordinates.
    var tileFrames: [FavoriteID: CGRect] = [:]

    private struct Card {
        let favorite: Favorite
        let height: CGFloat
        let view: FavoritePreviewHostingView
    }

    private let glance: FavoriteGlanceModel
    private let actions: SidebarActions
    private let session: WindowSession
    private var card: Card?
    private var hoveredID: FavoriteID?
    private var openTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    /// Goes up with every card, so an earlier card's height observation ends.
    private var generation = 0

    /// `session` is the window's.
    init(glance: FavoriteGlanceModel, actions: SidebarActions, session: WindowSession) {
        self.glance = glance
        self.actions = actions
        self.session = session
        for name in [SidebarDrag.began, NSMenu.didBeginTrackingNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            }
        }
    }

    /// The favorite whose card is on screen.
    var shownFavorite: Favorite? { card?.favorite }

    // MARK: Pointer

    /// Opens the card after a moment, or switches an open card to this favorite at once.
    func pointerEntered(_ favorite: Favorite) {
        openTask?.cancel()
        hoveredID = favorite.id
        guard !isActive(favorite) else {
            // Its page is on screen already. A card open for another tile still closes.
            if card != nil { scheduleHide() }
            return
        }
        closeTask?.cancel()
        if let card {
            if card.favorite.id != favorite.id { show(favorite) }
            return
        }
        openTask = Task { [weak self, openDelay] in
            guard (try? await Task.sleep(for: openDelay)) != nil else { return }
            self?.show(favorite)
        }
    }

    /// Between two tiles the exit can arrive after the next tile's entry; then it changes nothing.
    func pointerExited(_ favorite: Favorite) {
        guard hoveredID == favorite.id else { return }
        hoveredID = nil
        openTask?.cancel()
        if card != nil { scheduleHide() }
    }

    func cardHoverChanged(_ hovered: Bool) {
        if hovered { closeTask?.cancel() } else { scheduleHide() }
    }

    private func scheduleHide() {
        closeTask?.cancel()
        closeTask = Task { [weak self, closeDelay] in
            guard (try? await Task.sleep(for: closeDelay)) != nil else { return }
            self?.hide()
        }
    }

    // MARK: Showing

    func hide() {
        forgetCard()
        overlays?.hide(Self.overlayID)
    }

    private func forgetCard() {
        openTask?.cancel()
        closeTask?.cancel()
        hoveredID = nil
        card = nil
    }

    private func isActive(_ favorite: Favorite) -> Bool {
        FavoriteTile.State(favorite, tabs: actions.tabs, session: session) == .active
    }

    private func show(_ favorite: Favorite) {
        // Overlays belong to the focused window, and a click on the card opens the page there.
        guard actions.tabs.currentSession === session, !isActive(favorite) else { return }
        let content = FavoritePreviewCard(favorite: favorite, glance: glance,
                                          liveIcon: actions.liveIconState(for: favorite, in: session)?.favicon,
                                          onOpen: { [weak self] in self?.open(favorite) },
                                          onJoin: { [weak self] in self?.join($0) })
        let view = FavoritePreviewHostingView(rootView: content)
        // The panel sets the card's size, not the other way round.
        view.sizingOptions = []
        view.safeAreaRegions = []
        view.onHoverChange = { [weak self] in self?.cardHoverChanged($0) }
        generation += 1
        present(Card(favorite: favorite, height: FavoritePreviewCard.height(for: favorite, glance: glance), view: view))
        followHeight(generation)
        Task { [glance] in await glance.refreshMeetings(for: favorite) }
    }

    private func present(_ newCard: Card) {
        guard let overlays, let frame = cardFrame(for: newCard.favorite.id, height: newCard.height) else { return }
        overlays.showView(Self.overlayID, view: newCard.view, at: .window(frame),
                          options: .init(takesFocus: false, dismissOnOutsideClick: true),
                          onDismiss: { [weak self] in self?.forgetCard() })
        card = newCard
    }

    /// Resizes the open card when its page loads or unloads, or when meetings arrive.
    private func followHeight(_ observed: Int) {
        guard observed == generation, let card else { return }
        let height = withObservationTracking {
            FavoritePreviewCard.height(for: card.favorite, glance: glance)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followHeight(observed) }
        }
        guard height != card.height else { return }
        // Showing it again moves the view to a new panel, which can report the pointer leaving
        // the old one. That must not close a card the pointer is still on.
        let isClosing = closeTask.map { !$0.isCancelled } ?? false
        present(Card(favorite: card.favorite, height: height, view: card.view))
        if !isClosing { closeTask?.cancel() }
    }

    /// Goes through screen coordinates: the sidebar may be in the window or in AppShell's reveal panel.
    private func cardFrame(for id: FavoriteID, height: CGFloat) -> CGRect? {
        guard let tile = tileFrames[id], let gridHost, let container, let content = overlays?.window?.contentView,
              let tileRect = Self.convert(tile, of: gridHost, toTopLeftOf: content),
              let sidebarRect = Self.convert(container.bounds, of: container, toTopLeftOf: content) else { return nil }
        let lowest = content.bounds.height - height - Self.gap
        return CGRect(x: sidebarRect.maxX + Self.gap, y: max(Self.gap, min(tileRect.minY, lowest)),
                      width: FavoritePreviewCard.width, height: height)
    }

    private static func convert(_ rect: CGRect, of view: NSView, toTopLeftOf content: NSView) -> CGRect? {
        guard let source = view.window, let target = content.window else { return nil }
        let screen = source.convertToScreen(view.convert(rect, to: nil))
        let local = content.convert(target.convertFromScreen(screen), from: nil)
        guard !content.isFlipped else { return local }
        return CGRect(x: local.minX, y: content.bounds.height - local.maxY, width: local.width, height: local.height)
    }

    // MARK: Clicks on the card

    func open(_ favorite: Favorite) {
        hide()
        Task { await actions.openFavorite(favorite) }
    }

    func join(_ url: URL) {
        hide()
        Task { await actions.tabs.openTab(url, placement: .top, activate: true) }
    }
}

/// Hosts the card in a panel that is never key: SwiftUI's own hover and the first click
/// cannot be relied on there, so this view reports the pointer and takes the first click.
final class FavoritePreviewHostingView: NSHostingView<FavoritePreviewCard> {
    var onHoverChange: ((Bool) -> Void)?
    private lazy var hoverArea = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !trackingAreas.contains(hoverArea) { addTrackingArea(hoverArea) }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === hoverArea { onHoverChange?(true) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === hoverArea { onHoverChange?(false) }
    }
}

/// Reports a tile's frame and the pointer over it to the preview.
struct FavoritePreviewTrigger: ViewModifier {
    let favorite: Favorite
    let preview: FavoritePreviewController?

    func body(content: Content) -> some View {
        content
            // Not `.global`: inside NSHostingView that is the window's space, not the hosting view's.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FavoritesGrid.coordinateSpace)) } action: { frame in
                preview?.tileFrames[favorite.id] = frame
            }
            .onHover { hovered in
                if hovered { preview?.pointerEntered(favorite) } else { preview?.pointerExited(favorite) }
            }
    }
}

/// The card: the favorite's icon, title and site, a picture of its page, and its next meeting.
struct FavoritePreviewCard: View {
    static let width: CGFloat = 320
    static let pictureSize = CGSize(width: 304, height: 180)
    static let headerHeight: CGFloat = 44
    static let meetingHeight: CGFloat = 64

    let favorite: Favorite
    let glance: FavoriteGlanceModel
    let liveIcon: NSImage?
    let onOpen: () -> Void
    let onJoin: (URL) -> Void
    @State private var picture: NSImage?
    @State private var isPictureReady = false

    static func height(for favorite: Favorite, glance: FavoriteGlanceModel) -> CGFloat {
        (glance.hasPage(favorite) ? 236 : 96)
            + (glance.showsMeetingRow(for: favorite, now: .now) ? meetingHeight : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if glance.hasPage(favorite) {
                pagePicture.padding(.top, 4).padding(.bottom, 8)
            } else {
                Text(FavoriteGlanceText.notOpen)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
            }
            if glance.showsMeetingRow(for: favorite, now: .now) {
                TimelineView(.periodic(from: .now, by: 30)) { _ in meetingRow(now: .now) }
            }
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .accessibilityIdentifier("favorite-preview")
        .task {
            picture = await glance.snapshot(for: favorite)
            isPictureReady = true
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            FavoriteIcon(favorite: favorite, liveIcon: liveIcon, size: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(favorite.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                if let host = FavoriteMatching.host(favorite.url) {
                    Text(host).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let unread = glance.unread(for: favorite) {
                Text(FavoriteGlanceText.unread(unread)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.headerHeight)
    }

    private var pagePicture: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let picture {
                Image(nsImage: picture).resizable().scaledToFill()
                    .frame(width: Self.pictureSize.width, height: Self.pictureSize.height, alignment: .top)
            } else if isPictureReady {
                Text(FavoriteGlanceText.noPreview).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.pictureSize.width, height: Self.pictureSize.height)
        .clipShape(RoundedRectangle.continuous(CornerRadius.row))
        // The clipped part of a tall picture would still take clicks meant for Join.
        .allowsHitTesting(false)
    }

    private func meetingRow(now: Date) -> some View {
        HStack(spacing: 8) {
            if let meeting = glance.nextMeeting(for: favorite, now: now) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(meeting.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(FavoriteGlanceText.meetingTime(
                        (meeting.start..<meeting.end).formatted(.interval.hour().minute()),
                        CalendarMeetings.relativeTime(of: meeting, now: now)))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let url = meeting.joinURL {
                    Button { onJoin(url) } label: {
                        Text(FavoriteGlanceText.join)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle.continuous(CornerRadius.control).fill(Color.accentColor))
                    }
                    .buttonStyle(ChromeButtonStyle())
                }
            } else {
                Text(FavoriteGlanceText.noMeetings).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.meetingHeight)
    }
}
