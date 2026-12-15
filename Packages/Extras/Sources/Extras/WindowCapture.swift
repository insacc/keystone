import AppKit
@preconcurrency import ScreenCaptureKit

/// A picture of one of Keystone's own windows, for attaching to a report.
/// macOS lets an app capture its own windows without Screen Recording access.
enum WindowCapture {
    /// Needs the own-process capture API.
    static var isAvailable: Bool {
        if #available(macOS 14.4, *) { true } else { false }
    }

    /// JPEG data at point size, which keeps it readable and well under Sentry's 2 MB advice.
    nonisolated static func jpeg(windowNumber: Int) async -> Data? {
        guard #available(macOS 14.4, *),
              let content = try? await SCShareableContent.currentProcess,
              let window = content.windows.first(where: { Int($0.windowID) == windowNumber }) else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width)
        configuration.height = Int(window.frame.height)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}
