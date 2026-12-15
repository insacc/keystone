import AppKit

/// The tab list's scroll view, scrolled like Arc's sidebar: a thin overlay
/// scroller (whatever the system scroll-bar setting) that sits in the trailing
/// gutter against the sidebar's edge instead of over the rows.
@MainActor
final class SidebarScrollView: NSScrollView {
    /// Width kept free to the right of the rows; the scroller lives here.
    let trailingGutter: CGFloat

    init(trailingGutter: CGFloat) {
        self.trailingGutter = trailingGutter
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = false
        super.scrollerStyle = .overlay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// AppKit resets the style when the user changes "Show scroll bars" or
    /// plugs in a mouse; keep it overlay (the requested style is ignored on purpose).
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        // swiftlint:disable:next unused_setter_value
        set { super.scrollerStyle = .overlay }
    }

    override func tile() {
        super.tile()
        // Rows end where every other sidebar section ends.
        var clipFrame = contentView.frame
        clipFrame.size.width = max(0, bounds.width - trailingGutter)
        contentView.frame = clipFrame
        // The scroller hugs the sidebar's trailing edge, full height.
        guard let scroller = verticalScroller else { return }
        let width = NSScroller.scrollerWidth(for: scroller.controlSize, scrollerStyle: .overlay)
        scroller.frame = NSRect(x: bounds.maxX - width, y: bounds.minY, width: width, height: bounds.height)
    }
}
