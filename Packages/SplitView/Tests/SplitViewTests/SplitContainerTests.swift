import AppKit
import BrowserCore
@testable import SplitView
import Testing

/// Four panes fit in a page too narrow for 280 pt each, and the saved ratios apply.
@MainActor
@Test func paneFramesFollowTheRatios() {
    let container = SplitContainerView(splitID: SidebarItemID("split"))
    container.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
    let entries = ["a", "b", "c", "d"].map {
        SplitContainerView.Entry(id: SidebarItemID($0), view: NSView(), title: $0)
    }
    func widths(_ count: Int, _ ratios: [Double] = []) -> [CGFloat] {
        container.update(entries: Array(entries.prefix(count)), layout: SplitLayout(ratios: ratios), focused: entries[0].id)
        container.layoutSubtreeIfNeeded()
        return container.panes.map(\.frame.width)
    }
    for width in widths(2, [0.3, 0.7]).enumerated() {
        #expect(abs(width.element - [297.6, 694.4][width.offset]) <= 1)
    }
    for width in widths(4) { #expect(abs(width - 244) <= 1) }
    container.setFrameSize(NSSize(width: 1600, height: 700))
    container.layoutSubtreeIfNeeded()
    for pane in container.panes { #expect(abs(pane.frame.width - 394) <= 1) }
    #expect(abs(container.panes[1].frame.minX - container.panes[0].frame.maxX - 8) <= 0.5, "8 pt gaps")
}

/// A container with `count` panes, and its split view.
@MainActor
private func makeContainer(_ count: Int, layout: SplitLayout = SplitLayout(),
                           size: NSSize) throws -> (SplitContainerView, NSSplitView) {
    let container = SplitContainerView(splitID: SidebarItemID("split"))
    let entries = (0..<count).map {
        SplitContainerView.Entry(id: SidebarItemID("pane\($0)"), view: NSView(), title: "\($0)")
    }
    container.setFrameSize(size)
    container.update(entries: entries, layout: layout, focused: entries.first?.id)
    container.layoutSubtreeIfNeeded()
    let splitView = try #require(container.subviews.first as? NSSplitView)
    return (container, splitView)
}

/// `setPosition` goes through the same limits as a drag of the gap.
@MainActor
@Test func draggedGapsStopAtTheMinimumOnBothSides() throws {
    for orientation in [SplitLayout.Orientation.horizontal, .vertical] {
        let (container, splitView) = try makeContainer(2, layout: SplitLayout(orientation: orientation),
                                                       size: NSSize(width: 1000, height: 1000))
        func lengths() -> [CGFloat] {
            container.layoutSubtreeIfNeeded()
            return container.panes.map { orientation == .horizontal ? $0.frame.width : $0.frame.height }
        }
        splitView.setPosition(950, ofDividerAt: 0)
        #expect(lengths() == [712, 280], "\(orientation)")
        splitView.setPosition(50, ofDividerAt: 0)
        #expect(lengths() == [280, 712], "\(orientation)")
    }
}

/// "Toggle Layout" turns the panes and keeps their shares.
@MainActor
@Test func togglingTheLayoutKeepsTheShares() throws {
    let (container, _) = try makeContainer(2, layout: SplitLayout(ratios: [0.6, 0.4]), size: NSSize(width: 1008, height: 1008))
    #expect(container.panes.map(\.frame.width) == [600, 400])
    let entries = container.panes.map { SplitContainerView.Entry(id: $0.id, view: NSView(), title: "") }
    container.update(entries: entries, layout: SplitLayout(orientation: .vertical, ratios: [0.6, 0.4]), focused: nil)
    container.layoutSubtreeIfNeeded()
    #expect(container.panes.map(\.frame.height) == [600, 400])
    #expect(container.panes.map(\.frame.width) == [1008, 1008])
}

/// Without room for 280 pt each, the gaps stay where they are, whatever the rounding.
@MainActor
@Test func gapsDoNotMoveInTightSplits() throws {
    for width in [1000, 1021, 1022, 1023] as [CGFloat] {
        let (container, splitView) = try makeContainer(4, size: NSSize(width: width, height: 700))
        let before = container.panes.map(\.frame)
        for index in 0..<3 {
            for offset in [60, -60] as [CGFloat] {
                splitView.setPosition(before[index].maxX + offset, ofDividerAt: index)
                container.layoutSubtreeIfNeeded()
                #expect(container.panes.map(\.frame) == before, "width \(width), gap \(index), by \(offset)")
            }
        }
    }
}

/// AppKit once asked about a divider after the last pane on a mouse-down, which crashed the app.
@MainActor
@Test func dividersWithoutTwoPanesAreIgnored() throws {
    for count in 1...4 {
        let (container, splitView) = try makeContainer(count, size: NSSize(width: 1600, height: 700))
        for index in [-1, count - 1, count] {
            #expect(container.splitView(splitView, constrainMinCoordinate: 12, ofSubviewAt: index) == 12)
            #expect(container.splitView(splitView, constrainMaxCoordinate: 34, ofSubviewAt: index) == 34)
        }

        // A view that is not a pane gives NSSplitView a real divider after the last one.
        let before = container.panes.map(\.frame)
        var reported: [[Double]] = []
        container.onRatiosChanged = { reported.append($0) }
        splitView.addArrangedSubview(NSView())
        splitView.setPosition(before[count - 1].maxX - 60, ofDividerAt: count - 1)
        container.layoutSubtreeIfNeeded()
        #expect(container.panes.map(\.frame) == before, "\(count) panes")
        #expect(reported.isEmpty, "\(count) panes")
    }
}

/// At launch the panes are added before the page area has a size: only drags may change the saved sizes.
@MainActor
@Test func savedSizesSurviveLayoutAtLaunch() async throws {
    for saved in [[0.7, 0.3], [0.4, 0.25, 0.35], [0.31, 0.21, 0.24, 0.24]] {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1600, height: 800), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let (container, splitView) = try makeContainer(saved.count, layout: SplitLayout(ratios: saved), size: .zero)
        var reported: [[Double]] = []
        container.onRatiosChanged = { reported.append($0) }
        window.contentView?.addSubview(container)
        window.layoutIfNeeded()
        for size in [NSSize(width: 0, height: 800), NSSize(width: 40, height: 800), NSSize(width: 1500, height: 800)] {
            container.setFrameSize(size)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(reported.isEmpty, "\(saved) became \(reported)")
        let total = 1500 - 8 * CGFloat(saved.count - 1)
        for (pane, ratio) in zip(container.panes, saved) {
            #expect(abs(pane.frame.width - total * ratio) <= 1.5, "\(saved): \(pane.frame.width)")
        }

        // A drag is still reported.
        splitView.setPosition(container.panes[0].frame.maxX - 20, ofDividerAt: 0)
        window.layoutIfNeeded()
        let last = try #require(reported.last)
        #expect(last.count == saved.count && last[0] < saved[0])
    }
}
