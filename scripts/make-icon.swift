// Draws the NegativeLab app icon and writes an .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ ctx: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// A small landscape: sky, sun, two hills. `negative` draws it as an orange-masked negative.
func drawScene(_ ctx: CGContext, in r: CGRect, negative: Bool) {
    let sky = negative ? [rgb(0x7A3410), rgb(0xC46A22)] : [rgb(0x2F8DF5), rgb(0xBFE4FF)]
    gradient(ctx, sky, from: CGPoint(x: r.midX, y: r.maxY), to: CGPoint(x: r.midX, y: r.minY + r.height * 0.3))

    ctx.setFillColor(negative ? rgb(0x2B3F9E) : rgb(0xFFD84A))
    let sun = r.height * 0.15
    ctx.fillEllipse(in: CGRect(x: r.minX + r.width * 0.70 - sun, y: r.minY + r.height * 0.66 - sun, width: sun * 2, height: sun * 2))

    func hill(_ color: CGColor, start: CGFloat, peakX: CGFloat, peak: CGFloat, end: CGFloat) {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + r.height * start))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * end),
                       control: CGPoint(x: r.minX + r.width * peakX, y: r.minY + r.height * peak))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.closeSubpath()
        ctx.addPath(p)
        ctx.setFillColor(color)
        ctx.fillPath()
    }
    hill(negative ? rgb(0xE89A78) : rgb(0x3FAE63), start: 0.30, peakX: 0.30, peak: 0.78, end: 0.34)
    hill(negative ? rgb(0xF6C2A0) : rgb(0x23804A), start: 0.16, peakX: 0.72, peak: 0.62, end: 0.10)
}

func drawIcon(size: CGFloat) -> CGImage {
    let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: size / 1024, y: size / 1024)

    // macOS icon grid: 824 pt rounded square centered on a 1024 canvas, with a soft shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(rgb(0xF08A24))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    gradient(ctx, [rgb(0xFFB347), rgb(0xE5611A)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))

    // Film strip, tilted, running off both sides.
    ctx.translateBy(x: 512, y: 512)
    ctx.rotate(by: -10 * .pi / 180)
    ctx.translateBy(x: -512, y: -512)
    let strip = CGRect(x: -200, y: 252, width: 1424, height: 520)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x5A1E00, 0.45))
    ctx.setFillColor(rgb(0x1B1B1E))
    ctx.fill(strip)
    ctx.restoreGState()

    // Sprocket holes show the amber through.
    ctx.setFillColor(rgb(0xFFB85C))
    var x: CGFloat = -180
    while x < 1250 {
        for y in [strip.maxY - 34 - 44, strip.minY + 34] {
            ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: 62, height: 44), cornerWidth: 11, cornerHeight: 11, transform: nil))
        }
        x += 118
    }
    ctx.fillPath()

    // The frame: left of the diagonal is the negative, right is the developed positive.
    let frame = CGRect(x: 512 - 262, y: 512 - 148, width: 524, height: 296)
    let frameShape = CGPath(roundedRect: frame, cornerWidth: 16, cornerHeight: 16, transform: nil)
    let top = CGPoint(x: frame.minX + frame.width * 0.60, y: frame.maxY)
    let bottom = CGPoint(x: frame.minX + frame.width * 0.40, y: frame.minY)

    ctx.saveGState()
    ctx.addPath(frameShape)
    ctx.clip()
    drawScene(ctx, in: frame, negative: false)
    ctx.saveGState()
    ctx.beginPath()
    ctx.addLines(between: [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.minX, y: frame.maxY), top, bottom])
    ctx.closePath()
    ctx.clip()
    drawScene(ctx, in: frame, negative: true)
    ctx.restoreGState()
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.95))
    ctx.setLineWidth(7)
    ctx.move(to: CGPoint(x: top.x + 4, y: top.y + 20))
    ctx.addLine(to: CGPoint(x: bottom.x - 4, y: bottom.y - 20))
    ctx.strokePath()
    ctx.restoreGState()

    ctx.addPath(frameShape)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.18))
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()

    // Soft highlight along the top edge of the body.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    gradient(ctx, [rgb(0xFFFFFF, 0.22), rgb(0xFFFFFF, 0)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 780))
    ctx.restoreGState()

    return ctx.makeImage()!
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output.iconset>\n".utf8))
    exit(1)
}
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.removeItem(at: out)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, drawIcon(size: CGFloat(points * scale)), nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(name)") }
}
