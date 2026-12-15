import AppKit
import CEFBridge
import EngineKit

@MainActor
public final class CEFDownload: EngineDownload {
    public let id: UInt32
    public private(set) var url: URL?
    public private(set) var suggestedFileName: String
    public private(set) var mimeType: String
    public internal(set) var destination: URL?
    public private(set) var receivedBytes: Int64 = 0
    public private(set) var totalBytes: Int64 = -1
    public private(set) var bytesPerSecond: Int64 = 0
    public private(set) var status: DownloadStatus = .inProgress
    private weak var tab: CEFTab?

    init(info: KSDownloadInfo, tab: CEFTab) {
        id = info.identifier
        url = URL(string: info.url)
        suggestedFileName = info.suggestedFileName
        mimeType = info.mimeType
        self.tab = tab
        apply(info)
    }

    func apply(_ info: KSDownloadInfo) {
        receivedBytes = info.receivedBytes
        totalBytes = info.totalBytes > 0 ? info.totalBytes : -1
        bytesPerSecond = info.currentSpeed
        if !info.fullPath.isEmpty { destination = URL(fileURLWithPath: info.fullPath) }
        status = if info.complete {
            .complete
        } else if info.canceled {
            .canceled
        } else if info.interrupted {
            .interrupted
        } else if info.paused {
            .paused
        } else {
            .inProgress
        }
    }

    func markCanceled() { status = .canceled }

    public func cancel() { tab?.browserView.cancelDownload(id) }
    public func pause() { tab?.browserView.pauseDownload(id) }
    public func resume() { tab?.browserView.resumeDownload(id) }

    /// `name.ext`, `name (1).ext`, … : the first path that does not exist yet.
    nonisolated static func uniqueDestination(for url: URL, fileManager: FileManager = .default) -> URL {
        guard fileManager.fileExists(atPath: url.path) else { return url }
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var index = 1
        while true {
            let name = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            let candidate = directory.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }
}

/// Native fallbacks used when the tab delegate does not handle a dialog itself.
@MainActor
enum DefaultPanels {
    static func run(_ dialog: JavaScriptDialog, in window: NSWindow?) async -> JavaScriptDialogResult {
        let alert = NSAlert()
        alert.messageText = dialog.kind == .beforeUnload
            ? (dialog.isReload ? "Reload this site?" : "Leave this site?")
            : (URL(string: dialog.origin)?.host() ?? dialog.origin)
        alert.informativeText = dialog.kind == .beforeUnload ? "Changes you made may not be saved." : dialog.message
        alert.addButton(withTitle: dialog.kind == .beforeUnload ? (dialog.isReload ? "Reload" : "Leave") : "OK")
        if dialog.kind != .alert { alert.addButton(withTitle: "Cancel") }
        var field: NSTextField?
        if dialog.kind == .prompt {
            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            input.stringValue = dialog.defaultPromptText
            alert.accessoryView = input
            field = input
        }
        let response: NSApplication.ModalResponse
        if let window {
            response = await alert.beginSheetModal(for: window)
        } else {
            response = alert.runModal()
        }
        let accepted = response == .alertFirstButtonReturn
        return JavaScriptDialogResult(accepted: accepted, promptText: accepted ? field?.stringValue : nil)
    }

    static func choose(_ request: FileChooserRequest, in window: NSWindow?) async -> [URL] {
        let panel: NSSavePanel
        if request.mode == .save {
            panel = NSSavePanel()
            panel.nameFieldStringValue = (request.defaultPath as NSString).lastPathComponent
        } else {
            let open = NSOpenPanel()
            open.allowsMultipleSelection = request.mode == .openMultiple
            open.canChooseDirectories = request.mode == .openFolder
            open.canChooseFiles = request.mode != .openFolder
            panel = open
        }
        if !request.title.isEmpty { panel.title = request.title }
        let response: NSApplication.ModalResponse
        if let window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        guard response == .OK else { return [] }
        if let open = panel as? NSOpenPanel { return open.urls }
        return panel.url.map { [$0] } ?? []
    }
}
