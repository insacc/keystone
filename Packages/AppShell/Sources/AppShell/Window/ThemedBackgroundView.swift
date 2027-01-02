import AppKit
import CoreImage
import DesignSystem

/// The theme behind the chrome (the sidebar and the window around the page):
/// the active palette's gradient at its sidebar opacity, plus film grain.
/// Follows `Palette.didChange`, cross-fading over 300 ms when asked to.
@MainActor
final class ThemedBackgroundView: NSView {
    static let fadeDuration: CFTimeInterval = 0.3

    private let gradient = CAGradientLayer()
    private let grain = CALayer()
    /// Drawn instead of the active palette, whatever that changes to (incognito windows).
    var fixedPalette: ThemePalette? {
        didSet { apply(animated: false) }
    }
    /// Set once in init, read in deinit (NotificationCenter is thread-safe).
    nonisolated(unsafe) private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(gradient)
        layer?.addSublayer(grain)
        // Diagonal, like Arc: lighter at the top-right, deeper toward the bottom-left
        // (layer y points up).
        gradient.startPoint = CGPoint(x: 1, y: 1)
        gradient.endPoint = CGPoint(x: 0, y: 0)
        grain.compositingFilter = "overlayBlendMode"
        if let noise = Self.noiseImage {
            grain.backgroundColor = NSColor(patternImage: noise).cgColor
        }
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
        apply(animated: false)
        let center = NotificationCenter.default
        observer = center.addObserver(forName: Palette.didChange, object: nil, queue: .main) { [weak self] note in
            let animated = note.userInfo?["animated"] as? Bool ?? false
            MainActor.assumeIsolated { self?.apply(animated: animated) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        grain.frame = bounds
        CATransaction.commit()
    }

    func apply(animated: Bool) {
        let palette = fixedPalette ?? Palette.current
        let themed = fixedPalette != nil || Palette.isThemed
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? Self.fadeDuration : 0)
        CATransaction.setDisableActions(!animated)
        let stops = palette.gradient.isEmpty ? [RGBAColor.white] : palette.gradient
        gradient.colors = (stops.count == 1 ? [stops[0], stops[0]] : stops).map(\.cgColor)
        gradient.opacity = themed ? Float(palette.sidebarOpacity) : 0
        grain.opacity = themed ? Float(palette.grain * 0.35) : 0
        CATransaction.commit()
        window?.appearance = themed ? NSAppearance(named: palette.isDark ? .darkAqua : .aqua) : nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply(animated: false)
    }

    /// 128 pt of grey noise, made once with Core Image.
    private static let noiseImage: NSImage? = {
        guard let random = CIFilter(name: "CIRandomGenerator")?.outputImage,
              let mono = CIFilter(name: "CIColorControls", parameters: [
                  kCIInputImageKey: random,
                  kCIInputSaturationKey: 0,
                  kCIInputContrastKey: 1.1,
              ])?.outputImage else { return nil }
        let rect = CGRect(x: 0, y: 0, width: 128, height: 128)
        guard let cgImage = CIContext().createCGImage(mono, from: rect) else { return nil }
        return NSImage(cgImage: cgImage, size: rect.size)
    }()
}
