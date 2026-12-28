import AppKit
import EngineKit
@testable import Essentials
import Foundation
import SwiftUI
import Testing

// Drags real rows with synthetic events, in a transparent window outside every
// screen. The drag is caught where SwiftUI hands it to AppKit, so no drag
// session ever starts on the Mac running the tests.

// Serialized: every test sends its events through the one shared NSApplication, and
// interleaved presses in different windows cancel each other's drags.
@MainActor
@Suite(.serialized)
struct DownloadDragTests {
    @Test func onlyFinishedDownloadsStillOnDiskCanBeDragged() async throws {
        let fixture = try await DragFixture()
        defer { fixture.cleanUp() }
        let (model, record) = (fixture.model, fixture.record)
        #expect(model.draggableFile(for: record) == fixture.file)

        for status in [DownloadStatus.inProgress, .paused, .canceled, .interrupted] {
            record.status = status
            #expect(model.draggableFile(for: record) == nil)
        }

        record.status = .complete
        try FileManager.default.removeItem(at: fixture.file)
        #expect(model.draggableFile(for: record) == nil)
    }

    @Test func draggingAFinishedRowOffersACopyOfItsFile() async throws {
        let fixture = try await DragFixture()
        defer { fixture.cleanUp() }
        let drags = try await fixture.dragRow()
        #expect(drags.count == 1)
        let drag = try #require(drags.first)
        #expect(drag.files.map(\.standardizedFileURL) == [fixture.file.standardizedFileURL])
        // Copy only: a drop on a Finder folder must never move the original.
        #expect(drag.outsideApplication == .copy)
        #expect(drag.withinApplication == .copy)
    }

    @Test(arguments: [DownloadStatus.inProgress, .paused, .canceled, .interrupted])
    func unfinishedRowsDoNotStartADrag(status: DownloadStatus) async throws {
        let fixture = try await DragFixture()
        defer { fixture.cleanUp() }
        fixture.record.status = status
        #expect(try await fixture.dragRow().isEmpty)
        // The same gesture does drag once the download is finished, so the events reach the row.
        fixture.record.status = .complete
        #expect(try await fixture.dragRow().count == 1)
    }

    @Test func draggingARowWhoseFileIsGoneOffersNothing() async throws {
        let fixture = try await DragFixture()
        defer { fixture.cleanUp() }
        // The same gesture offers the file while it exists, so the events reach the row.
        #expect(try await fixture.dragRow().flatMap(\.files).count == 1)
        // Deleted after the row was drawn, so only the check at drag time can catch it.
        let drags = try await fixture.dragRow { try FileManager.default.removeItem(at: fixture.file) }
        #expect(drags.flatMap(\.files).isEmpty)
        #expect(drags.flatMap(\.types).isEmpty)
    }
}

// MARK: Helpers

/// A finished download with its file on disk.
@MainActor
private struct DragFixture {
    let harness: Harness
    let folder: URL
    let file: URL
    let record: DownloadRecord
    var model: DownloadsModel { harness.essentials.downloads }

    init() async throws {
        harness = try await Harness()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        harness.essentials.downloads.folder = folder
        let (_, tab) = try await harness.open("https://a.example/")
        let download = tab.simulateDownload(url: URL(string: "https://a.example/report.pdf")!,
                                            suggestedFileName: "résumé 2026.pdf", totalBytes: 10)
        record = try #require(harness.essentials.downloads.records.first)
        file = try #require(record.destination)
        try Data(count: 10).write(to: file)
        download.simulateProgress(10)
        #expect(record.status == .complete)
    }

    func cleanUp() {
        harness.tabs.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Presses the row, drags it sideways and releases it; returns the drags that began.
    func dragRow(afterDrawing: () throws -> Void = {}) async throws -> [CapturedDrag] {
        DragCapture.install()
        let size = NSSize(width: 340, height: 60)
        let host = NSHostingView(rootView: DownloadRow(record: record, model: model).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        try afterDrawing()

        func send(_ type: NSEvent.EventType, atX x: CGFloat) async throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: size.height / 2), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
            NSApplication.shared.sendEvent(event)
            try await Task.sleep(for: .milliseconds(30))
        }
        try await send(.leftMouseDown, atX: 100)
        for step in 1...10 { try await send(.leftMouseDragged, atX: 100 + CGFloat(step) * 6) }
        try await Task.sleep(for: .milliseconds(200))
        try await send(.leftMouseUp, atX: 160)
        return DragCapture.drags.filter { $0.window == window.windowNumber }
    }
}

private struct CapturedDrag {
    let window: Int
    let files: [URL]
    let types: [NSPasteboard.PasteboardType]
    let outsideApplication: NSDragOperation
    let withinApplication: NSDragOperation
}

/// Replaces AppKit's drag start for the test process and records what would have been dragged.
@MainActor
private enum DragCapture {
    static var drags: [CapturedDrag] = []
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        // SwiftUI uses the gesture variant on newer systems, the event one on older ones.
        for (original, replacement) in [
            ("beginDraggingSessionWithItems:event:source:", #selector(NSView.captureDrag(with:event:source:))),
            ("beginDraggingSessionWithItems:gesture:source:", #selector(NSView.captureDrag(with:gesture:source:))),
        ] {
            guard let target = class_getInstanceMethod(NSView.self, NSSelectorFromString(original)),
                  let capture = class_getInstanceMethod(NSView.self, replacement) else { continue }
            method_setImplementation(target, method_getImplementation(capture))
        }
    }

    static func record(_ items: [NSDraggingItem], from view: NSView, source: any NSDraggingSource) -> NSDraggingSession {
        let session = NSDraggingSession()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects(items.compactMap { $0.item as? any NSPasteboardWriting })
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        drags.append(CapturedDrag(
            window: view.window?.windowNumber ?? 0,
            files: files ?? [],
            types: pasteboard.types ?? [],
            outsideApplication: source.draggingSession(session, sourceOperationMaskFor: .outsideApplication),
            withinApplication: source.draggingSession(session, sourceOperationMaskFor: .withinApplication)
        ))
        return session
    }
}

extension NSView {
    @objc fileprivate func captureDrag(with items: [NSDraggingItem], event: NSEvent,
                                       source: any NSDraggingSource) -> NSDraggingSession {
        DragCapture.record(items, from: self, source: source)
    }

    @objc fileprivate func captureDrag(with items: [NSDraggingItem], gesture: NSGestureRecognizer?,
                                       source: any NSDraggingSource) -> NSDraggingSession {
        DragCapture.record(items, from: self, source: source)
    }
}
