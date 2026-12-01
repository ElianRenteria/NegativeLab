import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// One output frame found in a scan.
public struct DetectedFrame {
    /// nil for full frame; 0 (left/top) or 1 (right/bottom) for half frame.
    public var halfIndex: Int?
    public var crop: CGRect
    public var stats: FrameStats
    /// True when frame or split detection fell back to a default.
    public var needsReview: Bool
}

/// Result of analyzing one scan file.
public struct SourceAnalysis {
    /// Linear proxy of the whole scan, bitmap-backed, long edge at most `Pipeline.proxyLongEdge`.
    public var proxy: CIImage
    /// Full pixel size of the scan.
    public var nativeSize: CGSize
    public var frameRect: CGRect
    public var split: HalfSplit?
    public var frames: [DetectedFrame]
}

public enum Pipeline {
    public static let proxyLongEdge = 1024

    public static func analyze(url: URL, format: FrameFormat, filmType: FilmType) throws -> SourceAnalysis {
        let loaded = try RawLoader.load(url: url, maxLongEdge: proxyLongEdge)
        guard let proxy = Renderer.shared.rasterize(loaded) else { throw RawLoader.LoadError.unreadable(url) }
        let buffer = Renderer.shared.pixelBuffer(from: proxy)

        let positive = filmType.isPositive
        let detection = FrameDetector.detectFrame(in: buffer, positive: positive)
        var split: HalfSplit?
        var crops: [(Int?, CGRect)] = [(nil, detection.frame)]
        var needsReview = !detection.confident
        var base = detection.base
        if format == .half {
            let s = FrameDetector.splitHalfFrame(in: buffer, frame: detection.frame, positive: positive)
            let rects = FrameDetector.halfRects(frame: detection.frame, split: s)
            split = s
            crops = [(0, rects[0]), (1, rects[1])]
            needsReview = needsReview || !s.confident
            if base == nil, s.confident, !positive {
                base = FrameDetector.medianRGB(buffer, in: FrameDetector.gapBox(in: buffer, frame: detection.frame, split: s), excluding: nil)
            }
        }
        let baseDensity = base.map { FilmAnalyzer.baseDensity($0, filmType: filmType) }
        let frames = crops.map { half, crop in
            DetectedFrame(
                halfIndex: half,
                crop: crop,
                stats: FilmAnalyzer.frameStats(buffer: buffer, region: crop, filmType: filmType, baseDensity: baseDensity),
                needsReview: needsReview
            )
        }
        return SourceAnalysis(
            proxy: proxy, nativeSize: RawLoader.pixelSize(url: url) ?? proxy.extent.size,
            frameRect: detection.frame, split: split, frames: frames
        )
    }

    /// Statistics for a (manually changed) crop of an already loaded proxy.
    public static func stats(proxy: CIImage, crop: CGRect, filmType: FilmType, baseDensity: SIMD3<Float>?) -> FrameStats {
        FilmAnalyzer.frameStats(
            buffer: Renderer.shared.pixelBuffer(from: proxy), region: crop, filmType: filmType, baseDensity: baseDensity
        )
    }

    /// Black/white densities for every frame; with roll consistency the color balance is shared.
    public static func resolveAll(
        _ stats: [FrameStats], rollConsistency: Bool, filmType: FilmType = .colorNegative
    ) -> [FilmAnalysis] {
        let roll = rollConsistency ? FilmAnalyzer.rollBalance(stats, filmType: filmType) : nil
        return stats.map { FilmAnalyzer.resolve($0, roll: roll, filmType: filmType) }
    }

    /// 8-bit sRGB rendering for on-screen previews.
    /// - Parameters:
    ///   - showDustMask: tint the pixels dust removal would replace instead of replacing them.
    ///   - viewport: part of the output to render (unit rect, top-left origin); nil = all of it.
    ///   - maxPixels: the result is scaled down to fit this size; it is never scaled up.
    public static func renderCGImage(
        linear: CIImage, spec: FrameSpec, showDustMask: Bool = false,
        viewport: CGRect? = nil, maxPixels: CGSize? = nil
    ) -> CGImage? {
        display(NegativeConverter.positive(from: linear, spec: spec, showDustMask: showDustMask),
                viewport: viewport, maxPixels: maxPixels)
    }

    /// 8-bit sRGB rendering of the unconverted scan for a frame.
    public static func renderSourceCGImage(
        linear: CIImage, geometry: FrameGeometry, viewport: CGRect? = nil, maxPixels: CGSize? = nil
    ) -> CGImage? {
        display(NegativeConverter.source(from: linear, geometry: geometry), viewport: viewport, maxPixels: maxPixels)
    }

    static func display(_ image: CIImage, viewport: CGRect?, maxPixels: CGSize?) -> CGImage? {
        var out = image
        if let viewport { out = NegativeConverter.crop(out, unit: viewport) }
        guard !out.extent.isEmpty else { return nil }
        if let maxPixels {
            let s = min(maxPixels.width / out.extent.width, maxPixels.height / out.extent.height)
            if s < 1, s > 0 {
                let scale = CIFilter.lanczosScaleTransform()
                scale.inputImage = out.clampedToExtent()
                scale.scale = Float(s)
                scale.aspectRatio = 1
                let size = CGRect(x: 0, y: 0, width: (out.extent.width * s).rounded(), height: (out.extent.height * s).rounded())
                out = (scale.outputImage ?? out).cropped(to: size)
            }
        }
        return Renderer.shared.cgImage(out, format: .RGBA8, colorSpace: Renderer.sRGB)
    }

    /// Mean scan color (linear) in a small square around a unit point (top-left origin).
    public static func sample(linear: CIImage, sourceUnit p: CGPoint, radius: CGFloat = 4) -> SIMD3<Float> {
        let e = linear.extent
        let x = e.minX + p.x * e.width
        let y = e.minY + (1 - p.y) * e.height
        let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2 + 1, height: radius * 2 + 1)
            .integral.intersection(e)
        guard !rect.isEmpty else { return .zero }
        let buffer = Renderer.shared.pixelBuffer(from: linear.cropped(to: rect))
        var sum = SIMD3<Float>()
        for py in 0..<buffer.height {
            for px in 0..<buffer.width { sum += buffer.rgb(x: px, y: py) }
        }
        return sum / Float(buffer.width * buffer.height)
    }

    /// Full-resolution conversion of one frame, written to `destination`.
    public static func export(url: URL, spec: FrameSpec, to destination: URL, options: ExportOptions) throws {
        let linear = try RawLoader.load(url: url)
        let positive = NegativeConverter.positive(from: linear, spec: spec)
        try Exporter.write(positive, to: destination, options: options, metadata: Exporter.sourceMetadata(url))
    }
}
