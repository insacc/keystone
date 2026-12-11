import AppKit
import AppShell
import EngineKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let features = FeatureRegistry()
    private var mainWindowController: MainWindowController?
    let engine: any Engine

    init(engine: any Engine) {
        self.engine = engine
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installFeatures(into: features)

        let controller = MainWindowController()
        controller.showWindow(nil)
        mainWindowController = controller
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}
