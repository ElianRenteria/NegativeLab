import CoreGraphics
import CoreImage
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

        let detection = FrameDetector.detectFrame(in: buffer)
        var split: HalfSplit?
        var crops: [(Int?, CGRect)] = [(nil, detection.frame)]
        var needsReview = !detection.confident
        var base = detection.base
        if format == .half {
            let s = FrameDetector.splitHalfFrame(in: buffer, frame: detection.frame)
            let rects = FrameDetector.halfRects(frame: detection.frame, split: s)
            split = s
            crops = [(0, rects[0]), (1, rects[1])]
            needsReview = needsReview || !s.confident
            if base == nil, s.confident {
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
        return SourceAnalysis(proxy: proxy, frameRect: detection.frame, split: split, frames: frames)
    }

    /// Statistics for a (manually changed) crop of an already loaded proxy.
    public static func stats(proxy: CIImage, crop: CGRect, filmType: FilmType, baseDensity: SIMD3<Float>?) -> FrameStats {
        FilmAnalyzer.frameStats(
            buffer: Renderer.shared.pixelBuffer(from: proxy), region: crop, filmType: filmType, baseDensity: baseDensity
        )
    }

    /// Black/white densities for every frame; with roll consistency the color balance is shared.
    public static func resolveAll(_ stats: [FrameStats], rollConsistency: Bool) -> [FilmAnalysis] {
        let roll = rollConsistency ? FilmAnalyzer.rollBalance(stats) : nil
        return stats.map { FilmAnalyzer.resolve($0, roll: roll) }
    }

    /// 8-bit sRGB rendering for on-screen previews.
    public static func renderCGImage(linear: CIImage, spec: FrameSpec) -> CGImage? {
        Renderer.shared.cgImage(NegativeConverter.positive(from: linear, spec: spec), format: .RGBA8, colorSpace: Renderer.sRGB)
    }

    /// Full-resolution conversion of one frame, written to `destination`.
    public static func export(url: URL, spec: FrameSpec, to destination: URL, options: ExportOptions) throws {
        let linear = try RawLoader.load(url: url)
        let positive = NegativeConverter.positive(from: linear, spec: spec)
        try Exporter.write(positive, to: destination, options: options, metadata: Exporter.sourceMetadata(url))
    }
}
