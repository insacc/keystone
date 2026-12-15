// Renders Keystone's artwork: the app icon set and the installer (DMG) window background.
//
//   swift scripts/render-artwork.swift
//
// Writes App/Resources/Assets.xcassets/AppIcon.appiconset/*.png and
// App/Release/dmg-background.png (+ @2x). The output is committed; re-run after editing.
import AppKit
import CoreText

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

// MARK: Palette

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let violetTop = rgb(0x8B5CF6)
let violetMid = rgb(0x5B3FD0)
let indigoDeep = rgb(0x1E1648)

// MARK: Drawing helpers

func bitmap(_ width: Int, _ height: Int) -> CGContext {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.setShouldAntialias(true)
    return context
}

func save(_ context: CGContext, to path: String) {
    let url = root.appendingPathComponent(path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

func linear(_ context: CGContext, _ colors: [CGColor], from start: CGPoint, to end: CGPoint) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
                              locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end,
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// One stone (voussoir) of a semicircular arch: the ring between `inner` and `outer`
/// from `start` to `end` degrees. Callers stroke it with round joins to soften the corners.
func voussoirPath(center: CGPoint, inner: CGFloat, outer: CGFloat, start: CGFloat, end: CGFloat) -> CGPath {
    let radians = { (degrees: CGFloat) in degrees * .pi / 180 }
    let path = CGMutablePath()
    path.addArc(center: center, radius: outer, startAngle: radians(start), endAngle: radians(end), clockwise: false)
    path.addArc(center: center, radius: inner, startAngle: radians(end), endAngle: radians(start), clockwise: true)
    path.closeSubpath()
    return path
}

/// Fills `path` with its corners rounded by `round` points (a same-colour round-joined stroke),
/// as one layer so translucent colours don't double up where fill and stroke overlap.
func fillRounded(_ context: CGContext, _ path: CGPath, color: CGColor, round: CGFloat) {
    context.saveGState()
    context.setAlpha(color.alpha)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.setFillColor(color.copy(alpha: 1)!)
    context.setStrokeColor(color.copy(alpha: 1)!)
    context.setLineJoin(.round)
    context.setLineWidth(round * 2)
    context.addPath(path)
    context.drawPath(using: .fillStroke)
    context.endTransparencyLayer()
    context.restoreGState()
}

// MARK: App icon

/// macOS icon grid: an 824-point rounded square centred on a 1024 canvas, with a soft drop shadow.
func renderIcon(size: Int) -> CGContext {
    let context = bitmap(size, size)
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0x000000, 0.35))
    context.addPath(shape)
    context.setFillColor(indigoDeep)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    linear(context, [violetTop, violetMid, indigoDeep], from: CGPoint(x: 300, y: 924), to: CGPoint(x: 724, y: 100))
    // Soft light from the top edge.
    linear(context, [rgb(0xFFFFFF, 0.22), rgb(0xFFFFFF, 0)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 560))

    // An arch of seven stones: the six side stones translucent, the keystone at the top lit and
    // raised slightly, so it reads as the stone that holds the rest.
    let archCenter = CGPoint(x: 512, y: 300)
    let inner: CGFloat = 205, outer: CGFloat = 350, round: CGFloat = 10, gap: CGFloat = 10
    let keySpan: CGFloat = 34
    let sideSpan = (180 - keySpan) / 6
    var bounds: [(CGFloat, CGFloat)] = []
    for index in 0..<3 { bounds.append((CGFloat(index) * sideSpan, CGFloat(index + 1) * sideSpan)) }
    bounds.append((90 - keySpan / 2, 90 + keySpan / 2))
    for index in 0..<3 { bounds.append((90 + keySpan / 2 + CGFloat(index) * sideSpan, 90 + keySpan / 2 + CGFloat(index + 1) * sideSpan)) }
    for (index, (start, end)) in bounds.enumerated() {
        let isKey = index == 3
        // Trim the gap (in points, at mid-radius) and the rounding stroke from each side.
        let trim = (gap / 2 + round) / ((inner + outer) / 2) * 180 / .pi
        let path = voussoirPath(center: archCenter, inner: inner + round, outer: outer - round,
                                start: start + trim, end: end - trim)
        if isKey {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0x0B0820, 0.55))
            fillRounded(context, path, color: rgb(0xFFFFFF), round: round)
            context.restoreGState()
        } else {
            fillRounded(context, path, color: rgb(0xFFFFFF, 0.3), round: round)
        }
    }
    // The arch's two piers, standing under the end stones.
    for x in [archCenter.x - outer, archCenter.x + inner] {
        let pier = CGRect(x: x + round, y: 190 + round, width: outer - inner - round * 2,
                          height: archCenter.y - 190 - gap - round * 2)
        fillRounded(context, CGPath(rect: pier, transform: nil), color: rgb(0xFFFFFF, 0.3), round: round)
    }

    // Hairline highlight around the tile.
    context.addPath(CGPath(roundedRect: tile.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
    context.setStrokeColor(rgb(0xFFFFFF, 0.18))
    context.setLineWidth(4)
    context.strokePath()
    context.restoreGState()
    return context
}

let iconFolder = "App/Resources/Assets.xcassets/AppIcon.appiconset"
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let suffix = factor == 1 ? "" : "@2x"
        let name = "icon_\(points)x\(points)\(suffix).png"
        save(renderIcon(size: points * factor), to: "\(iconFolder)/\(name)")
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(factor)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try! json.write(to: root.appendingPathComponent("\(iconFolder)/Contents.json"))

// MARK: Installer background

/// 640x400 points. Finder places the app at (170, 205) and Applications at (470, 205)
/// (package.sh), measured from the top-left; this art leaves those spots clear.
func renderBackground(scale: CGFloat) -> CGContext {
    let width: CGFloat = 640, height: CGFloat = 400
    let context = bitmap(Int(width * scale), Int(height * scale))
    context.scaleBy(x: scale, y: scale)

    // Light, because Finder draws the icon labels in black over a background picture.
    linear(context, [rgb(0xFBFAFF), rgb(0xE9E3FB)], from: CGPoint(x: 0, y: height), to: CGPoint(x: width, y: 0))
    // A violet glow behind the icons.
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [rgb(0x8B5CF6, 0.16), rgb(0x8B5CF6, 0)] as CFArray, locations: nil)!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 320, y: 195), startRadius: 0,
                               endCenter: CGPoint(x: 320, y: 195), endRadius: 300, options: [])

    func text(_ string: String, size: CGFloat, weight: NSFont.Weight, color: CGColor, centerY: CGFloat,
              tracking: CGFloat = 0) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor(cgColor: color)!,
            .kern: tracking,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.textPosition = CGPoint(x: (width - bounds.width) / 2 - bounds.minX, y: centerY - bounds.midY)
        CTLineDraw(line, context)
    }

    text("Keystone", size: 30, weight: .semibold, color: rgb(0x1E1648), centerY: height - 52, tracking: 0.4)
    text("Drag to Applications to install", size: 13, weight: .regular, color: rgb(0x1E1648, 0.55), centerY: 58)

    // Arrow from the app to Applications (icons are 128 points wide, centred at x 170 and 470).
    let arrowY = height - 205
    context.setStrokeColor(rgb(0x6D4AE0, 0.7))
    context.setLineWidth(3)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineDash(phase: 0, lengths: [0.1, 9])
    context.move(to: CGPoint(x: 258, y: arrowY))
    context.addLine(to: CGPoint(x: 372, y: arrowY))
    context.strokePath()
    context.setLineDash(phase: 0, lengths: [])
    context.move(to: CGPoint(x: 370, y: arrowY + 10))
    context.addLine(to: CGPoint(x: 382, y: arrowY))
    context.addLine(to: CGPoint(x: 370, y: arrowY - 10))
    context.strokePath()
    return context
}

save(renderBackground(scale: 1), to: "App/Release/dmg-background.png")
save(renderBackground(scale: 2), to: "App/Release/dmg-background@2x.png")
print("Rendered the app icon and the installer background.")
