import AppKit
import AppShell
import EngineKit
import Foundation

/// One download as the UI shows it; survives the engine object going away.
@MainActor
@Observable
final class DownloadRecord: Identifiable {
    let id = UUID()
    let sourceURL: URL?
    let pageURL: URL?
    var fileName: String
    var destination: URL?
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = -1
    var bytesPerSecond: Int64 = 0
    var status: DownloadStatus = .inProgress
    @ObservationIgnored weak var download: (any EngineDownload)?

    init(download: any EngineDownload, pageURL: URL?) {
        sourceURL = download.url
        self.pageURL = pageURL
        fileName = download.suggestedFileName
        self.download = download
    }

    /// 0...1, or nil when the size is unknown.
    var fraction: Double? {
        guard totalBytes > 0 else { return status == .complete ? 1 : nil }
        return min(1, Double(receivedBytes) / Double(totalBytes))
    }

    var isActive: Bool { status == .inProgress || status == .paused }
}

/// Downloads: where they go, their progress, quarantine, and the actions on them.
@MainActor
@Observable
final class DownloadsModel {
    static let folderKey = "essentials.downloadsFolder"

    private(set) var records: [DownloadRecord] = []
    var folder: URL
    @ObservationIgnored private var byEngineObject: [ObjectIdentifier: DownloadRecord] = [:]
    /// Starts a download of a URL again (retry). Default: load it in the active tab,
    /// which Chromium turns into a download without leaving the page.
    @ObservationIgnored var restart: ((URL) -> Void)?
    @ObservationIgnored let fileManager = FileManager.default
    /// Whether the quarantine mark names the file's URL and page. macOS keeps both on disk,
    /// so an incognito session leaves them out.
    @ObservationIgnored let savesSources: Bool
    /// Puts quarantine properties on a file. Tests watch it: macOS never gives the URLs back.
    @ObservationIgnored var applyQuarantine: (URL, [String: Any]) -> Void = DownloadsModel.setQuarantine

    init(folder: URL? = nil, savesSources: Bool = true) {
        self.savesSources = savesSources
        self.folder = folder ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
    }

    var active: [DownloadRecord] { records.filter(\.isActive) }

    /// Overall progress of running downloads (nil when none, or sizes unknown).
    var overallFraction: Double? {
        let running = active.filter { $0.totalBytes > 0 }
        guard !running.isEmpty else { return nil }
        let total = running.reduce(Int64(0)) { $0 + $1.totalBytes }
        return Double(running.reduce(Int64(0)) { $0 + $1.receivedBytes }) / Double(total)
    }

    // MARK: Engine events

    func destination(for download: any EngineDownload, from tab: any EngineTab) -> URL {
        let record = DownloadRecord(download: download, pageURL: tab.state.url)
        let target = Self.uniqueURL(for: Self.sanitized(download.suggestedFileName), in: folder, fileManager: fileManager)
        record.destination = target
        record.fileName = target.lastPathComponent
        records.insert(record, at: 0)
        byEngineObject[ObjectIdentifier(download)] = record
        return target
    }

    func updated(_ download: any EngineDownload) {
        guard let record = byEngineObject[ObjectIdentifier(download)] else { return }
        let wasComplete = record.status == .complete
        record.receivedBytes = download.receivedBytes
        record.totalBytes = download.totalBytes
        record.bytesPerSecond = download.bytesPerSecond
        record.status = download.status
        if let destination = download.destination {
            record.destination = destination
            record.fileName = destination.lastPathComponent
        }
        if record.status == .complete, !wasComplete, let file = record.destination {
            applyQuarantine(file, Self.quarantineProperties(source: savesSources ? record.sourceURL : nil,
                                                            page: savesSources ? record.pageURL : nil))
        }
        if !record.isActive { byEngineObject[ObjectIdentifier(download)] = nil }
    }

    // MARK: Actions

    func cancel(_ record: DownloadRecord) {
        record.download?.cancel()
        if record.download == nil { record.status = .canceled }
    }

    func retry(_ record: DownloadRecord) {
        guard let url = record.sourceURL else { return }
        records.removeAll { $0.id == record.id }
        restart?(url)
    }

    func open(_ record: DownloadRecord) {
        guard let file = record.destination, record.status == .complete else { return }
        NSWorkspace.shared.open(file)
    }

    func showInFinder(_ record: DownloadRecord) {
        guard let file = record.destination else { return }
        if fileManager.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            NSWorkspace.shared.open(folder)
        }
    }

    /// The file a finished download can be dragged out as, or nil while it runs,
    /// after it failed or was cancelled, or once the file is gone from disk.
    func draggableFile(for record: DownloadRecord) -> URL? {
        guard record.status == .complete, let file = record.destination,
              fileManager.fileExists(atPath: file.path) else { return nil }
        return file
    }

    func openFolder() {
        NSWorkspace.shared.open(folder)
    }

    func clearFinished() {
        records.removeAll { !$0.isActive }
    }

    // MARK: Files

    /// "report.pdf", then "report (1).pdf", "report (2).pdf"…
    nonisolated static func uniqueURL(for name: String, in folder: URL, fileManager: FileManager = .default) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var index = 1
        while fileManager.fileExists(atPath: candidate.path) {
            let numbered = "\(base) (\(index))" + (ext.isEmpty ? "" : ".\(ext)")
            candidate = folder.appendingPathComponent(numbered)
            index += 1
        }
        return candidate
    }

    nonisolated static func sanitized(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "download" : cleaned
    }

    /// The mark of a file downloaded from the web, like Safari's, so Gatekeeper checks it on open.
    nonisolated static func quarantineProperties(source: URL?, page: URL?) -> [String: Any] {
        var properties: [String: Any] = [
            "LSQuarantineAgentName": "Keystone",
            "LSQuarantineType": "LSQuarantineTypeWebDownload",
        ]
        if let source, source.scheme != "data" { properties["LSQuarantineDataURL"] = source }
        if let page { properties["LSQuarantineOriginURL"] = page }
        return properties
    }

    nonisolated static func setQuarantine(_ file: URL, _ properties: [String: Any]) {
        var values = URLResourceValues()
        values.quarantineProperties = properties
        var url = file
        do {
            try url.setResourceValues(values)
        } catch {
            NSLog("Essentials: cannot quarantine \(file.path): \(error)")
        }
    }

    static func describe(_ record: DownloadRecord) -> String {
        let formatter = ByteCountFormatter()
        switch record.status {
        case .complete:
            return formatter.string(fromByteCount: max(record.receivedBytes, record.totalBytes))
        case .canceled:
            return "Cancelled"
        case .interrupted:
            return "Failed"
        case .paused:
            return "Paused — \(formatter.string(fromByteCount: record.receivedBytes))"
        case .inProgress:
            let received = formatter.string(fromByteCount: record.receivedBytes)
            guard record.totalBytes > 0 else { return received }
            var text = "\(received) of \(formatter.string(fromByteCount: record.totalBytes))"
            if record.bytesPerSecond > 0 {
                text += " — \(formatter.string(fromByteCount: record.bytesPerSecond))/s"
            }
            return text
        }
    }
}
