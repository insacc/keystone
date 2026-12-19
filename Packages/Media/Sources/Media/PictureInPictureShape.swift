import AppKit
import DesignSystem

/// Rounds the floating video window to match Keystone's page cards. Chromium owns that window
/// and draws it square; its content view is layer-backed, so clipping that layer rounds it.
/// If the window or its layer can't be found, it keeps Chromium's square corners.
@MainActor
final class PictureInPictureShape {
    private var observers: [any NSObjectProtocol] = []

    func start() {
        guard observers.isEmpty else { return }
        // Occlusion changes when the window appears; Chromium may reset its layer on resize.
        let changes = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didResizeNotification,
        ]
        observers = changes.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
                guard let window = notification.object as? NSWindow else { return }
                MainActor.assumeIsolated { Self.round(window) }
            }
        }
    }

    static func round(_ window: NSWindow) {
        guard PictureInPictureCorners.isPictureInPicture(window), window.isVisible,
              let layer = window.contentView?.layer else { return }
        let radius = CornerRadius.card
        let isRounded = layer.cornerRadius == radius && layer.cornerCurve == .continuous && layer.masksToBounds
        let isClear = !window.isOpaque && window.backgroundColor == .clear
        guard !isRounded || !isClear else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        layer.applyCornerRadius(radius)
        layer.masksToBounds = true
        window.invalidateShadow()
    }
}
