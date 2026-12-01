import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

public enum NegativeConverter {
    /// Crops to a unit rectangle (top-left origin) and moves the result to the origin.
    public static func crop(_ image: CIImage, unit: CGRect) -> CIImage {
        let e = image.extent
        // Round each edge to the nearest pixel (expanding with `.integral` adds a row on float fuzz).
        let x0 = (e.minX + unit.minX * e.width).rounded()
        let x1 = (e.minX + unit.maxX * e.width).rounded()
        let y0 = (e.minY + (1 - unit.maxY) * e.height).rounded()
        let y1 = (e.minY + (1 - unit.minY) * e.height).rounded()
        let rect = CGRect(x: x0, y: y0, width: max(1, x1 - x0), height: max(1, y1 - y0)).intersection(e)
        return atOrigin(image.cropped(to: rect))
    }

    /// Applies flips, then clockwise quarter turns.
    public static func orient(_ image: CIImage, geometry g: FrameGeometry) -> CIImage {
        var t = CGAffineTransform.identity
        if g.flipH { t = t.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
        if g.flipV { t = t.concatenating(CGAffineTransform(scaleX: 1, y: -1)) }
        // Clockwise in Core Image's y-up space: (x, y) -> (y, -x). Exact integers avoid drift.
        let quarter = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        for _ in 0..<(((g.quarterTurns % 4) + 4) % 4) { t = t.concatenating(quarter) }
        return t.isIdentity ? image : atOrigin(image.transformed(by: t))
    }

    /// The scan cropped and turned for a frame, with no conversion (for viewing the negative).
    public static func source(from linear: CIImage, geometry: FrameGeometry) -> CIImage {
        orient(crop(linear, unit: geometry.crop), geometry: geometry)
    }

    /// Maps a point in a frame's output image to the scan. Both are unit points, top-left origin.
    public static func sourcePoint(forOutput p: CGPoint, geometry g: FrameGeometry) -> CGPoint {
        var x = p.x
        var y = p.y
        // Undo the clockwise quarter turns: a turn sends (x, y) to (1 - y, x).
        for _ in 0..<(((g.quarterTurns % 4) + 4) % 4) { (x, y) = (y, 1 - x) }
        if g.flipH { x = 1 - x }
        if g.flipV { y = 1 - y }
        return CGPoint(x: g.crop.minX + x * g.crop.width, y: g.crop.minY + y * g.crop.height)
    }

    /// Rec. 2020 luminance weights (the working space primaries).
    static let luma = SIMD3<Float>(0.2627, 0.6780, 0.0593)

    /// Scales color saturation around luminance; 1 leaves the image unchanged.
    public static func saturate(_ image: CIImage, amount s: Float) -> CIImage {
        guard abs(s - 1) > 1e-4 else { return image }
        let m = CIFilter.colorMatrix()
        let w = luma * (1 - s)
        m.inputImage = image
        m.rVector = CIVector(x: CGFloat(w.x + s), y: CGFloat(w.y), z: CGFloat(w.z), w: 0)
        m.gVector = CIVector(x: CGFloat(w.x), y: CGFloat(w.y + s), z: CGFloat(w.z), w: 0)
        m.bVector = CIVector(x: CGFloat(w.x), y: CGFloat(w.y), z: CGFloat(w.z + s), w: 0)
        m.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        m.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        return m.outputImage ?? image
    }

    /// Converts a linear scan to a linear positive for one output frame.
    /// - Parameter showDustMask: tint detected dust instead of removing it.
    public static func positive(from linear: CIImage, spec: FrameSpec, showDustMask: Bool = false) -> CIImage {
        var image = crop(linear, unit: spec.geometry.crop)

        if spec.filmType == .bwNegative {
            let mono = CIFilter.colorMatrix()
            let third = CIVector(x: 1.0 / 3, y: 1.0 / 3, z: 1.0 / 3, w: 0)
            mono.inputImage = image
            mono.rVector = third
            mono.gVector = third
            mono.bVector = third
            mono.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            mono.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            image = mono.outputImage ?? image
        }

        let curves = CIFilter.colorCurves()
        curves.inputImage = image
        curves.curvesData = ToneMapper(
            analysis: spec.analysis, adjustments: spec.adjustments, filmType: spec.filmType, look: spec.look
        ).lutData()
        curves.curvesDomain = CIVector(x: 0, y: 1)
        curves.colorSpace = Renderer.inversionSpace
        image = curves.outputImage ?? image

        if spec.filmType != .bwNegative { image = saturate(image, amount: spec.look.saturation) }

        if spec.dust != .off {
            let darkDust = spec.filmType.isPositive
            image = showDustMask
                ? DustRemover.overlay(on: image, strength: spec.dust, darkDust: darkDust)
                : DustRemover.apply(to: image, strength: spec.dust, darkDust: darkDust)
        }

        return orient(image, geometry: spec.geometry)
    }

    static func atOrigin(_ image: CIImage) -> CIImage {
        let e = image.extent
        return image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    }
}
