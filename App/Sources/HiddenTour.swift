import AppKit
import ObjectiveC

/// `KEYSTONE_UI_TOUR_HIDDEN=1` (with `KEYSTONE_UI_TOUR`): the tour runs without ever
/// showing on screen. Every window sits just under the wallpaper, where the window
/// server still draws it (so `screencapture -l` works) but nobody sees it; mouse
/// events pass through, there is no Dock icon or menu bar, and the app never activates.
/// AppKit entry points are replaced at launch so no code path can raise a window.
@MainActor
enum HiddenTour {
    static let isEnabled: Bool = UITour.folder != nil
        && ProcessInfo.processInfo.environment["KEYSTONE_UI_TOUR_HIDDEN"] == "1"

    /// One below the desktop picture: drawn, never visible. Not off screen: windows
    /// outside every display are not drawn and cannot be captured.
    nonisolated static let windowLevel = NSWindow.Level(
        rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)

    /// Follows the person across macOS Spaces (a window left on another Space may not
    /// draw), stays out of Mission Control and out of ⌘` cycling.
    nonisolated static let collectionBehavior: NSWindow.CollectionBehavior =
        [.canJoinAllSpaces, .transient, .ignoresCycle]

    private static var reportedActivation = false

    /// Replaces the AppKit methods that order, level or activate. Does nothing unless hidden.
    static func install() {
        #if DEBUG
        let probe = integrationProbe()
        defer { probe?() }
        #endif
        guard isEnabled else { return }
        let windowHooks: [(String, (IMP, Selector) -> Any)] = [
            ("setLevel:", setLevelHook),
            ("setIgnoresMouseEvents:", setIgnoresMouseEventsHook),
            ("orderWindow:relativeTo:", orderWindowHook),
            ("orderFrontRegardless", orderFrontRegardlessHook),
            ("addChildWindow:ordered:", addChildWindowHook),
        ]
        for (name, hook) in windowHooks {
            let selector = NSSelectorFromString(name)
            replace(requiredMethod(NSWindow.self, selector), selector, with: hook)
            // NSPanel inherits NSWindow's method unless it has its own; replace only its own,
            // or NSWindow's already-replaced method would be wrapped a second time.
            if let own = ownMethod(NSPanel.self, selector) {
                replace(own, selector, with: hook)
            }
        }
        for name in ["activate", "activateIgnoringOtherApps:"] {
            let selector = NSSelectorFromString(name)
            replace(requiredMethod(NSApplication.self, selector), selector, with: activateHook)
        }
        let policySelector = NSSelectorFromString("setActivationPolicy:")
        replace(requiredMethod(NSApplication.self, policySelector), policySelector, with: setActivationPolicyHook)
        let runningSelector = NSSelectorFromString("activateWithOptions:")
        if let method = class_getInstanceMethod(NSRunningApplication.self, runningSelector) {
            replace(method, runningSelector, with: runningApplicationActivateHook)
        }
    }

    /// One line per window that left hidden mode, plus app activation and policy problems.
    static func violations(in app: NSApplication) -> [String] {
        var problems: [String] = []
        for window in app.windows where window.isVisible && window.windowNumber > 0 {
            if window.level != windowLevel || !window.ignoresMouseEvents {
                problems.append("\(type(of: window)) '\(window.title)' #\(window.windowNumber) "
                    + "level=\(window.level.rawValue) ignoresMouseEvents=\(window.ignoresMouseEvents)")
            }
        }
        if app.isActive { problems.append("app is active") }
        if app.activationPolicy() != .accessory { problems.append("activation policy is not accessory") }
        return problems
    }

    #if DEBUG
    // scripts/check.sh runs each case in a fresh process because installation is permanent.
    private enum Probe: String {
        case unprotected, find, violation
    }

    private static func integrationProbe() -> (() -> Void)? {
        guard let value = ProcessInfo.processInfo.environment["KEYSTONE_POLICY_PROBE"],
              let probe = Probe(rawValue: value) else { return nil }
        let selector = NSSelectorFromString("setActivationPolicy:")
        let method = requiredMethod(NSApplication.self, selector)
        let implementation = method_getImplementation(method)
        let original = unsafeBitCast(implementation, to: ActivationPolicyIMP.self)
        if probe == .find {
            // Install beneath the production guard. Fail synchronously if even one unsafe
            // request reaches AppKit, including a change immediately undone in the same turn.
            guard isEnabled else { exit(1) }
            let monitor: @convention(block) (NSApplication, Int) -> Bool = { application, policy in
                guard policy == NSApplication.ActivationPolicy.accessory.rawValue else { exit(1) }
                return original(application, selector, policy)
            }
            method_setImplementation(method, imp_implementationWithBlock(monitor))
        }
        return {
            if probe == .unprotected {
                guard !isEnabled, method_getImplementation(method) == implementation else { exit(1) }
                let application = NSApplication.shared
                guard application.setActivationPolicy(.prohibited), application.activationPolicy() == .prohibited else {
                    exit(1)
                }
                // Exercise main.swift's real startup decision, stopping at the AppKit
                // boundary so a correct .regular request never creates a Dock icon.
                let verify: @convention(block) (NSApplication, Int) -> Bool = { _, policy in
                    guard policy == NSApplication.ActivationPolicy.regular.rawValue else { exit(1) }
                    print("policy probe: prohibited; startup requested regular")
                    exit(0)
                }
                method_setImplementation(method, imp_implementationWithBlock(verify))
                applyStartupPolicy(to: application)
                exit(1) // No setter call.
            }
            guard isEnabled, let folder = UITour.folder else { exit(1) }
            Task { @MainActor in
                let marker = probe == .find ? "06-find.ready" : "01-sidebar.done"
                let path = folder.appendingPathComponent(marker).path
                while !FileManager.default.fileExists(atPath: path) {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if probe == .violation {
                    // Bypass the hook once between steps. The next real validation must catch it.
                    guard original(NSApp, selector, NSApplication.ActivationPolicy.prohibited.rawValue) else { exit(1) }
                } else {
                    // Check the settled Find state, then exercise a late change even if AppKit
                    // didn't happen to request one on this OS version.
                    checkPolicyRejection()
                    print("policy probe: 06-find accessory")
                    await testSettingsAccessoryPolicy(in: folder)
                }
            }
        }
    }

    private static func checkPolicyRejection() {
        guard NSApp.activationPolicy() == .accessory, !NSApp.setActivationPolicy(.prohibited),
              NSApp.activationPolicy() == .accessory else { exit(1) }
    }

    /// Markers only synchronize the challenges. The setter monitor runs continuously.
    private static func testSettingsAccessoryPolicy(in folder: URL) async {
        func exists(_ marker: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(marker).path)
        }
        while !exists("19-settings.ready") {
            guard !exists("20-import.ready") else { exit(1) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !exists("20-import.ready") else { exit(1) }
        checkPolicyRejection()
        guard !NSApp.setActivationPolicy(.regular), NSApp.activationPolicy() == .accessory else { exit(1) }
        while !exists("20-import.ready") {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard exists("19-settings.done"), NSApp.activationPolicy() == .accessory else { exit(1) }
    }
    #endif

    // MARK: - Replacements

    private typealias VoidIMP = @convention(c) (NSWindow, Selector) -> Void
    private typealias IntIMP = @convention(c) (NSWindow, Selector, Int) -> Void
    private typealias BoolIMP = @convention(c) (NSWindow, Selector, Bool) -> Void
    private typealias OrderIMP = @convention(c) (NSWindow, Selector, Int, Int) -> Void
    private typealias ChildIMP = @convention(c) (NSWindow, Selector, NSWindow, Int) -> Void
    private typealias ActivationPolicyIMP = @convention(c) (NSApplication, Selector, Int) -> Bool
    private typealias ActivateIMP = @convention(c) (NSRunningApplication, Selector, UInt) -> Bool

    /// Window level, mouse pass-through and Spaces behaviour of a hidden window.
    /// The first two go through the replaced setters, so they end at the hidden values.
    private nonisolated static func pin(_ window: NSWindow) {
        MainActor.assumeIsolated {
            window.level = windowLevel
            window.ignoresMouseEvents = true
            window.collectionBehavior = collectionBehavior
        }
    }

    private nonisolated static func setLevelHook(_ original: IMP, _ selector: Selector) -> Any {
        let call = unsafeBitCast(original, to: IntIMP.self)
        let block: @convention(block) (NSWindow, Int) -> Void = { window, _ in
            call(window, selector, windowLevel.rawValue)
        }
        return block
    }

    private nonisolated static func setIgnoresMouseEventsHook(_ original: IMP, _ selector: Selector) -> Any {
        let call = unsafeBitCast(original, to: BoolIMP.self)
        let block: @convention(block) (NSWindow, Bool) -> Void = { window, _ in
            call(window, selector, true)
        }
        return block
    }

    private nonisolated static func orderWindowHook(_ original: IMP, _ selector: Selector) -> Any {
        let call = unsafeBitCast(original, to: OrderIMP.self)
        let block: @convention(block) (NSWindow, Int, Int) -> Void = { window, mode, relativeTo in
            if mode != NSWindow.OrderingMode.out.rawValue { pin(window) }
            call(window, selector, mode, relativeTo)
        }
        return block
    }

    private nonisolated static func orderFrontRegardlessHook(_ original: IMP, _ selector: Selector) -> Any {
        let call = unsafeBitCast(original, to: VoidIMP.self)
        let block: @convention(block) (NSWindow) -> Void = { window in
            pin(window)
            call(window, selector)
        }
        return block
    }

    private nonisolated static func addChildWindowHook(_ original: IMP, _ selector: Selector) -> Any {
        let call = unsafeBitCast(original, to: ChildIMP.self)
        let block: @convention(block) (NSWindow, NSWindow, Int) -> Void = { window, child, place in
            pin(child)
            call(window, selector, child, place)
            pin(child)
        }
        return block
    }

    /// `activate` and `activateIgnoringOtherApps:`: never activate; say so once.
    private nonisolated static func activateHook(_ original: IMP, _ selector: Selector) -> Any {
        let block: @convention(block) (NSApplication) -> Void = { _ in
            MainActor.assumeIsolated {
                guard !reportedActivation else { return }
                reportedActivation = true
                FileHandle.standardError.write(Data("hidden tour: blocked activation\n".utf8))
            }
        }
        return block
    }

    /// Focus requests can change the activation policy even after startup.
    private nonisolated static func setActivationPolicyHook(_ original: IMP, _ selector: Selector) -> Any {
        let call = unsafeBitCast(original, to: ActivationPolicyIMP.self)
        let block: @convention(block) (NSApplication, Int) -> Bool = { application, policy in
            guard policy == NSApplication.ActivationPolicy.accessory.rawValue else { return false }
            return call(application, selector, policy)
        }
        return block
    }

    private nonisolated static func runningApplicationActivateHook(_ original: IMP, _ selector: Selector) -> Any {
        let call = unsafeBitCast(original, to: ActivateIMP.self)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let block: @convention(block) (NSRunningApplication, UInt) -> Bool = { application, options in
            if application.processIdentifier == ownPID { return false }
            return call(application, selector, options)
        }
        return block
    }

    // MARK: - Runtime helpers

    private static func replace(_ method: Method, _ selector: Selector, with hook: (IMP, Selector) -> Any) {
        let original = method_getImplementation(method)
        method_setImplementation(method, imp_implementationWithBlock(hook(original, selector)))
    }

    /// The method, or exit: running on would show windows on the person's screen.
    private static func requiredMethod(_ cls: AnyClass, _ selector: Selector) -> Method {
        guard let method = class_getInstanceMethod(cls, selector) else {
            FileHandle.standardError.write(Data("hidden tour: cannot hook \(NSStringFromSelector(selector))\n".utf8))
            exit(1)
        }
        return method
    }

    /// The class's own implementation of `selector`, not one inherited from a superclass.
    private static func ownMethod(_ cls: AnyClass, _ selector: Selector) -> Method? {
        var count: UInt32 = 0
        guard let list = class_copyMethodList(cls, &count) else { return nil }
        defer { free(list) }
        for index in 0..<Int(count) where method_getName(list[index]) == selector {
            return list[index]
        }
        return nil
    }
}
