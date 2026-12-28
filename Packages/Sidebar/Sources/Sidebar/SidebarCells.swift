import AppKit
import BrowserCore
import DesignSystem
import EngineKit

/// Row background: rounded highlight for the active tab, a lighter one on hover.
@MainActor
final class SidebarRowView: NSTableRowView {
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            needsDisplay = true
            wash.set(opacity: washOpacity, appearance: effectiveAppearance, animated: false)
        }
    }
    var onHoverChange: ((Bool) -> Void)?
    private(set) var isHovered = false
    /// The hover wash fades like every other control's (DesignSystem).
    private let wash = InteractionWash(cornerRadius: CornerRadius.row)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.insertSublayer(wash.layer, at: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The wash's current opacity (tests).
    var washOpacity: Double { isActive ? 0 : Interaction.washOpacity(hovered: isHovered, pressed: false) }

    /// The highlight's area: the row without its share of the gap to its neighbours.
    var highlightRect: NSRect {
        bounds.insetBy(dx: 0, dy: SidebarOutline.rowSpacing / 2)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.layer.frame = highlightRect
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        wash.set(opacity: washOpacity, appearance: effectiveAppearance, animated: false)
    }

    /// Called by `SidebarOutline`, which tracks the pointer for the whole list.
    func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        wash.set(opacity: washOpacity, appearance: effectiveAppearance)
        onHoverChange?(hovered)
    }

    override func drawSelection(in dirtyRect: NSRect) {}

    /// Arc's active tab is a soft light card (white over the tinted sidebar). Hover
    /// is the shared wash layer, not drawn here.
    override func drawBackground(in dirtyRect: NSRect) {
        guard isActive else { return }
        let radius = CornerRadius.row
        let path = NSBezierPath(roundedRect: highlightRect, xRadius: radius, yRadius: radius)
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSGraphicsContext.saveGraphicsState()
        if !isDark {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.12)
            shadow.shadowOffset = NSSize(width: 0, height: -0.5)
            shadow.shadowBlurRadius = 1.5
            shadow.set()
        }
        (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.white.withAlphaComponent(0.9)).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// A tab or folder row: icon, title, and hover accessories.
@MainActor
final class ItemCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("sidebar.item")

    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    /// A split's tabs, one tile each, in place of the icon and title.
    let tiles = SplitRowTiles()
    let speaker = ChromeButton(symbol: "speaker.wave.2.fill", label: "Mute tab")
    let backToPinned = ChromeButton(symbol: "arrow.uturn.backward", label: "Back to pinned URL")
    let close = ChromeButton(symbol: "xmark", label: "Close tab")
    var onSpeaker: (() -> Void)?
    var onBackToPinned: (() -> Void)?
    var onClose: (() -> Void)?
    private var isHovered = false
    private var showsBackToPinned = false
    /// The live folder this row shows (nil: any other row).
    private var liveFolder: LiveFolderPayload?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
        icon.imageScaling = .scaleProportionallyDown
        title.lineBreakMode = .byTruncatingTail
        title.font = .systemFont(ofSize: 13)
        title.cell?.truncatesLastVisibleLine = true
        imageView = icon
        textField = title
        speaker.target = self
        speaker.action = #selector(speakerClicked)
        backToPinned.target = self
        backToPinned.action = #selector(backClicked)
        close.target = self
        close.action = #selector(closeClicked)
        let stack = NSStackView(views: [icon, title, tiles, speaker, backToPinned, close])
        stack.orientation = .horizontal
        // The title takes the slack, so the hover buttons sit at the trailing edge (Arc).
        stack.distribution = .fill
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tiles.isHidden = true
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconWidth,
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    private lazy var iconWidth = icon.widthAnchor.constraint(equalToConstant: 16)

    /// A split: one tile per tab, or its favicons side by side and its name once renamed.
    func configureSplit(item: SidebarItem, panes: [SplitRowTiles.Pane], audio: TabAudio) {
        // A refresh while the name is edited must not take the field away.
        // Without an open editor the edit is over, however it ended.
        guard !title.isEditable || title.currentEditor() == nil else { return }
        title.isEditable = false
        liveFolder = nil
        toolTip = nil
        showTiles(item.titleOverride == nil)
        tiles.update(panes)
        title.stringValue = item.titleOverride ?? panes.map(\.title).joined(separator: " | ")
        title.textColor = .labelColor
        let images = panes.map { $0.image ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil) }
        icon.image = Self.sideBySide(images.compactMap { $0 })
        icon.contentTintColor = nil
        iconWidth.constant = CGFloat(max(panes.count, 1)) * 18 - 2
        showSpeaker(audio)
        showsBackToPinned = false
        close.isHidden = false
        updateAccessories()
        setAccessibilityLabel("Split View: " + panes.map(\.title).joined(separator: ", "))
    }

    /// Shows a split's tiles, or the icon and title.
    private func showTiles(_ shows: Bool) {
        tiles.isHidden = !shows
        icon.isHidden = shows
        title.isHidden = shows
    }

    /// Makes room for the title field while a split is renamed.
    func showTitleForRenaming() {
        tiles.isHidden = true
        title.isHidden = false
    }

    /// 16-pt icons in a row, 2 pt apart.
    static func sideBySide(_ images: [NSImage]) -> NSImage {
        let size = NSSize(width: CGFloat(max(images.count, 1)) * 18 - 2, height: 16)
        return NSImage(size: size, flipped: false) { _ in
            for (index, image) in images.enumerated() {
                image.draw(in: NSRect(x: CGFloat(index) * 18, y: 0, width: 16, height: 16))
            }
            return true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Fills the row from an item and its live tab state.
    func configure(item: SidebarItem, state: TabState?, image: NSImage?) {
        let isFolder = item.kind == .folder
        let isNote = item.kind == .note
        iconWidth.constant = 16
        showTiles(false)
        title.stringValue = item.titleOverride ?? (state.map { $0.title.isEmpty ? item.displayTitle : $0.title }
            ?? item.displayTitle)
        // Pinned tabs without a loaded page read dimmer, like Arc's sleeping tabs.
        let isLoaded = state.map { !$0.isUnloaded } ?? false
        title.textColor = isFolder || isNote || isLoaded || item.section == .today ? .labelColor : .secondaryLabelColor
        if isNote, item.title.isEmpty, item.titleOverride == nil { title.stringValue = "Untitled Note" }
        icon.image = isFolder ? NSImage(systemSymbolName: "folder", accessibilityDescription: "Folder")
            : isNote ? NSImage(systemSymbolName: "note.text", accessibilityDescription: "Note")
            : (image ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil))
        icon.contentTintColor = isFolder || isNote || image == nil ? .secondaryLabelColor : nil
        showSpeaker(item.kind == .tab ? TabAudio(state) : .silent)
        let current = state?.url?.absoluteString ?? item.currentURL
        showsBackToPinned = item.section == .pinned && item.kind == .tab && item.pinnedURL != nil
            && current != nil && current != item.pinnedURL
        close.isHidden = isFolder
        updateAccessories()
        setAccessibilityLabel(title.stringValue)
        showLiveFolder(isFolder ? FolderPayload.decode(item).live : nil)
    }

    /// A live folder's own icon, status tooltip and label; clears the tooltip on other rows.
    private func showLiveFolder(_ live: LiveFolderPayload?) {
        liveFolder = live
        toolTip = live?.statusText()
        guard let live else { return }
        icon.image = NSImage(systemSymbolName: live.symbolName, accessibilityDescription: nil)
        icon.contentTintColor = live.lastError == nil ? .secondaryLabelColor : .systemOrange
        setAccessibilityLabel(LiveFolderText.accessibilityLabel(title.stringValue))
    }

    /// Shows the speaker for a playing or muted tab; its label says what a click does.
    private func showSpeaker(_ audio: TabAudio) {
        speaker.isHidden = audio == .silent
        speaker.symbol = audio.symbol
        speaker.toolTip = audio.actionLabel
        speaker.setAccessibilityLabel(audio.actionLabel)
    }

    func setHovered(_ hovered: Bool) {
        isHovered = hovered
        // "Updated 5 minutes ago" ages while the row is not redrawn.
        if hovered, let liveFolder { toolTip = liveFolder.statusText() }
        backToPinned.isHidden = !(showsBackToPinned && hovered)
        Interaction.animate { close.animator().alphaValue = hovered ? 1 : 0 }
    }

    /// Recycled cells start unhovered. Not `setHovered(false)`: that would fade ✕ out on the new row.
    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        updateAccessories()
    }

    private func updateAccessories() {
        close.alphaValue = isHovered ? 1 : 0
        backToPinned.isHidden = !(showsBackToPinned && isHovered)
    }

    @objc private func speakerClicked() { onSpeaker?() }
    @objc private func backClicked() { onBackToPinned?() }
    @objc private func closeClicked() { onClose?() }
}

/// The line between Pinned and Today, with "Clear" on hover.
@MainActor
final class DividerCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("sidebar.divider")
    let clear = NSButton(title: "Clear", target: nil, action: nil)
    var onClear: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
        let line = NSBox()
        line.boxType = .separator
        clear.bezelStyle = .inline
        clear.controlSize = .small
        clear.font = .systemFont(ofSize: 11)
        clear.target = self
        clear.action = #selector(clearClicked)
        clear.alphaValue = 0
        clear.setAccessibilityLabel("Clear Today tabs")
        for view in [line, clear] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // The line spans the list; on hover it makes room for "Clear" at its end.
        lineToEdge = line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        lineToClear = line.trailingAnchor.constraint(equalTo: clear.leadingAnchor, constant: -6)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            lineToEdge,
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            clear.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            clear.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var lineToEdge = NSLayoutConstraint()
    private var lineToClear = NSLayoutConstraint()

    func setHovered(_ hovered: Bool) {
        lineToEdge.isActive = !hovered
        lineToClear.isActive = hovered
        Interaction.animate {
            clear.animator().alphaValue = hovered ? 1 : 0
            layoutSubtreeIfNeeded()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        // Deactivate first: both constraints set the line's trailing edge.
        lineToClear.isActive = false
        lineToEdge.isActive = true
        clear.alphaValue = 0
    }

    @objc private func clearClicked() { onClear?() }
}

/// "+ New Tab".
@MainActor
final class NewTabCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("sidebar.newtab")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
        let icon = NSImageView(image: NSImage(systemSymbolName: "plus", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let label = NSTextField(labelWithString: "New Tab")
        label.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
