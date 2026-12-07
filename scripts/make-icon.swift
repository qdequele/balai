// Draws the app icon (a straw broom sweeping, on a dark tile) into an .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let output = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// A four-point star centred on (x, y).
func sparkle(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
    let k = r * 0.14
    let p = CGMutablePath()
    p.move(to: CGPoint(x: x, y: y + r))
    p.addQuadCurve(to: CGPoint(x: x + r, y: y), control: CGPoint(x: x + k, y: y + k))
    p.addQuadCurve(to: CGPoint(x: x, y: y - r), control: CGPoint(x: x + k, y: y - k))
    p.addQuadCurve(to: CGPoint(x: x - r, y: y), control: CGPoint(x: x - k, y: y - k))
    p.addQuadCurve(to: CGPoint(x: x, y: y + r), control: CGPoint(x: x - k, y: y + k))
    ctx.addPath(p)
    ctx.fillPath()
}

/// The icon on a 1024-unit canvas, on the macOS grid: an 824-unit rounded tile with a soft shadow.
/// `scale` is pixels per unit: shadows are not scaled by the context's transform.
func draw(in ctx: CGContext, scale: CGFloat) {
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 20 * scale, color: rgb(0x000000, 0.3))
    ctx.addPath(tile)
    ctx.setFillColor(rgb(0x101012))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let background = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                colors: [rgb(0x3A3A41), rgb(0x101012)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Sparkles where it is clean.
    ctx.setFillColor(rgb(0xFFFFFF))
    sparkle(ctx, 730, 330, 78)
    sparkle(ctx, 820, 450, 34)

    // The broom, drawn upright around (0, 0), then tilted 35° as if sweeping.
    ctx.saveGState()
    ctx.translateBy(x: 470, y: 540)
    ctx.scaleBy(x: 0.8, y: 0.8)
    ctx.rotate(by: -0.61)

    ctx.setFillColor(rgb(0xD39455))  // wooden handle
    ctx.addPath(CGPath(roundedRect: CGRect(x: -36, y: 40, width: 72, height: 480), cornerWidth: 36, cornerHeight: 36, transform: nil))
    ctx.fillPath()

    // Straw: a wide fan with a scalloped edge.
    let head = CGMutablePath()
    head.move(to: CGPoint(x: -88, y: 20))
    head.addLine(to: CGPoint(x: 88, y: 20))
    head.addCurve(to: CGPoint(x: 228, y: -330), control1: CGPoint(x: 130, y: -80), control2: CGPoint(x: 210, y: -220))
    let scallops = 4
    for i in 0..<scallops {
        let x0 = 228 - CGFloat(i) * 456 / CGFloat(scallops)
        let x1 = 228 - CGFloat(i + 1) * 456 / CGFloat(scallops)
        head.addQuadCurve(to: CGPoint(x: x1, y: -330), control: CGPoint(x: (x0 + x1) / 2, y: -380))
    }
    head.addCurve(to: CGPoint(x: -88, y: 20), control1: CGPoint(x: -210, y: -220), control2: CGPoint(x: -130, y: -80))
    head.closeSubpath()
    ctx.setFillColor(rgb(0xF7C948))
    ctx.addPath(head)
    ctx.fillPath()

    ctx.saveGState()
    ctx.addPath(head)
    ctx.clip()
    ctx.setStrokeColor(rgb(0xC9952A))
    ctx.setLineWidth(22)
    ctx.setLineCap(.round)
    for t in [-1.0, 0, 1.0] as [CGFloat] {
        ctx.move(to: CGPoint(x: t * 34, y: -10))
        ctx.addLine(to: CGPoint(x: t * 114, y: -290))
    }
    ctx.strokePath()
    ctx.restoreGState()

    // The red band where the handle meets the straw.
    ctx.setFillColor(rgb(0xE0483F))
    ctx.addPath(CGPath(roundedRect: CGRect(x: -106, y: -4, width: 212, height: 84), cornerWidth: 28, cornerHeight: 28, transform: nil))
    ctx.fillPath()
    ctx.setFillColor(rgb(0xA8322B))
    ctx.fill(CGRect(x: -106, y: 30, width: 212, height: 14))
    ctx.restoreGState()

    // A thin light rim, like the glass edge of current macOS icons.
    ctx.addPath(tile)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.16))
    ctx.setLineWidth(8)
    ctx.strokePath()
    ctx.restoreGState()
}

func render(_ pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    let scale = CGFloat(pixels) / 1024
    ctx.scaleBy(x: scale, y: scale)
    draw(in: ctx, scale: scale)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
    try render(points * scale).write(to: URL(fileURLWithPath: "\(output)/\(name)"))
}
