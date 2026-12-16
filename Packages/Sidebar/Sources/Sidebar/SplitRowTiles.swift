import AppKit
import BrowserCore
import DesignSystem

/// One tab of a split's sidebar row: favicon and title on a rounded tile, more
/// visible while its pane is focused.
@MainActor
final class SplitTileView: NSView {
    static let height: CGFloat = 24
    private static let iconSize: CGFloat = 16
    private static let padding: CGFloat = 6
    /// Below this width only the favicon fits.
    static let minimumTitleWidth: CGFloat = 56

    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    var isActive = false {
        didSet { if isActive != oldValue { updateColors() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Interaction.rowCornerRadius
        icon.imageScaling = .scaleProportionallyDown
        title.font = .systemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingTail
        addSubview(icon)
        addSubview(title)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(title text: String, image: NSImage?, isActive: Bool) {
        title.stringValue = text
        icon.image = image ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        icon.contentTintColor = image == nil ? .secondaryLabelColor : nil
        self.isActive = isActive
    }

    override func layout() {
        super.layout()
        let size = Self.iconSize
        title.isHidden = bounds.width < Self.minimumTitleWidth
        icon.frame = NSRect(x: title.isHidden ? (bounds.width - size) / 2 : Self.padding,
                            y: (bounds.height - size) / 2, width: size, height: size)
        let titleX = Self.padding + size + 5
        let titleHeight = title.intrinsicContentSize.height
        title.frame = NSRect(x: titleX, y: (bounds.height - titleHeight) / 2,
                             width: max(bounds.width - titleX - Self.padding, 0), height: titleHeight)
    }

    /// Layer colours are resolved once; re-resolve them when light/dark changes.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let opacity = isActive ? Interaction.activeOpacity : Interaction.activeOpacity / 3
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(opacity).cgColor
        }
    }
}

/// A split's tabs side by side in its one sidebar row, equally wide. They take no
/// mouse events: the row handles clicks (`pane(at:)`) and drags.
@MainActor
final class SplitRowTiles: NSStackView {
    struct Pane {
        var id: SidebarItemID
        var title: String
        var image: NSImage?
        var isActive: Bool
    }

    private(set) var tiles: [SplitTileView] = []
    private var paneIDs: [SidebarItemID] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        orientation = .horizontal
        distribution = .fillEqually
        spacing = 4
        setHuggingPriority(.defaultLow, for: .horizontal)
        setClippingResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ panes: [Pane]) {
        if tiles.count != panes.count {
            tiles.forEach { $0.removeFromSuperview() }
            tiles = panes.map { _ in SplitTileView() }
            tiles.forEach(addArrangedSubview)
        }
        paneIDs = panes.map(\.id)
        for (tile, pane) in zip(tiles, panes) {
            tile.update(title: pane.title, image: pane.image, isActive: pane.isActive)
        }
    }

    /// The pane under a point in this view's coordinates.
    func pane(at point: NSPoint) -> SidebarItemID? {
        zip(tiles, paneIDs).first { tile, _ in tile.frame.contains(point) }?.1
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
