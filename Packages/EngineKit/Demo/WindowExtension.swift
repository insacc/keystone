import Foundation

/// Chromium opens this window itself, without going through the demo's tab or popup code.
func makeWindowExtension() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    do {
        let manifest = """
            {"manifest_version": 3, "name": "Window test", "version": "1", "background": {"service_worker": "worker.js"}}
            """
        let worker = #"chrome.windows.create({ url: "about:blank", type: "popup", focused: false });"#
        try manifest.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try worker.write(to: folder.appendingPathComponent("worker.js"), atomically: true, encoding: .utf8)
        return folder
    } catch {
        try? FileManager.default.removeItem(at: folder)
        throw error
    }
}
