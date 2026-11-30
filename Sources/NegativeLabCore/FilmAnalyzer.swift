import CoreGraphics
import Foundation

/// Density percentiles of one frame, per channel, as absolute density (-log10 transmittance).
public struct FrameStats: Equatable, Codable, Sendable {
    public var low: SIMD3<Float>
    public var high: SIMD3<Float>
    /// Density of unexposed film measured from the rebate or frame gap, when one was visible.
    public var base: SIMD3<Float>?

    public init(low: SIMD3<Float>, high: SIMD3<Float>, base: SIMD3<Float>? = nil) {
        self.low = low
        self.high = high
        self.base = base
    }
}

/// Color balance shared by every frame of a roll.
public struct RollBalance: Equatable, Sendable {
    /// Film base density per channel: measured from rebates when visible, otherwise the
    /// lowest density seen anywhere on the roll.
    public var base: SIMD3<Float>
    /// Per-channel offset of the black point from the frame's channel mean.
    public var lowOffset: SIMD3<Float>
    /// Per-channel offset of the white point from the frame's channel mean.
    public var highOffset: SIMD3<Float>

    public init(base: SIMD3<Float>, lowOffset: SIMD3<Float>, highOffset: SIMD3<Float>) {
        self.base = base
        self.lowOffset = lowOffset
        self.highOffset = highOffset
    }
}

public enum FilmAnalyzer {
    public static let minTransmittance: Float = 1e-5
    public static let lowPercentile = 0.001
    public static let highPercentile = 0.999
    /// Smallest density range a frame is stretched over; keeps flat scenes flat.
    public static let minRange: Float = 0.6
    /// Fraction of the frame ignored on each side when gathering statistics.
    public static let analysisInset: CGFloat = 0.05
    /// How far a slide's white point is pulled toward neutral (0 = keep cast, 1 = fully neutral).
    public static let slideBalance: Float = 0.5
    /// Largest density range between a slide's white and black points.
    public static let slideMaxRange: Float = 3.0

    public static func density(_ t: Float) -> Float {
        -log10(max(t, minTransmittance))
    }

    /// - Parameter baseDensity: measured film base density, passed through to the result.
    public static func frameStats(
        buffer b: PixelBuffer, region: CGRect, filmType: FilmType, baseDensity: SIMD3<Float>? = nil
    ) -> FrameStats {
        let inner = region.insetBy(dx: region.width * analysisInset, dy: region.height * analysisInset)
        let box = b.box(forUnit: inner)
        let count = box.width * box.height
        guard count > 0 else { return FrameStats(low: .zero, high: SIMD3(repeating: 1), base: baseDensity) }

        var channels = [[Float]](repeating: [], count: 3)
        for c in 0..<3 { channels[c].reserveCapacity(count) }
        for y in box.y0..<box.y1 {
            for x in box.x0..<box.x1 {
                var v = b.rgb(x: x, y: y)
                if filmType == .bwNegative { v = SIMD3(repeating: (v.x + v.y + v.z) / 3) }
                channels[0].append(density(v.x))
                channels[1].append(density(v.y))
                channels[2].append(density(v.z))
            }
        }

        var low = SIMD3<Float>()
        var high = SIMD3<Float>()
        for c in 0..<3 {
            channels[c].sort()
            low[c] = pick(channels[c], lowPercentile)
            high[c] = pick(channels[c], highPercentile)
        }
        return FrameStats(low: low, high: high, base: baseDensity)
    }

    /// Density of a measured film base color (linear transmittance).
    public static func baseDensity(_ base: SIMD3<Float>, filmType: FilmType) -> SIMD3<Float> {
        let v = filmType == .bwNegative ? SIMD3(repeating: mean(base)) : base
        return SIMD3(density(v.x), density(v.y), density(v.z))
    }

    public static func rollBalance(_ stats: [FrameStats], filmType: FilmType = .colorNegative) -> RollBalance? {
        guard !stats.isEmpty else { return nil }
        if filmType.isPositive {
            // Slides: only the white balance (low density) is shared, pulled partway to neutral.
            var base = SIMD3<Float>()
            var lowOffset = SIMD3<Float>()
            for c in 0..<3 {
                base[c] = stats.map { $0.low[c] }.min()!
                lowOffset[c] = median(stats.map { $0.low[c] - mean($0.low) }) * slideBalance
            }
            return RollBalance(base: base, lowOffset: lowOffset, highOffset: .zero)
        }
        var base = SIMD3<Float>()
        var lowOffset = SIMD3<Float>()
        var highOffset = SIMD3<Float>()
        let measured = stats.compactMap(\.base)
        for c in 0..<3 {
            base[c] = measured.isEmpty ? stats.map { $0.low[c] }.min()! : median(measured.map { $0[c] })
            lowOffset[c] = median(stats.map { $0.low[c] - mean($0.low) })
            highOffset[c] = median(stats.map { $0.high[c] - mean($0.high) })
        }
        // Unexposed film is a true black, so a measured base gives the shadow balance directly.
        if !measured.isEmpty { lowOffset = centered(base) }
        return RollBalance(base: base, lowOffset: lowOffset, highOffset: highOffset)
    }

    /// Black and white densities for one frame.
    ///
    /// The color balance is a pair of zero-mean per-channel offsets (shadows, highlights):
    /// from the roll when given, else from the frame's measured film base, else from the
    /// frame's own percentiles. The levels are then placed so no channel clips beyond its
    /// percentiles.
    public static func resolve(_ stats: FrameStats, roll: RollBalance?, filmType: FilmType = .colorNegative) -> FilmAnalysis {
        if filmType.isPositive { return resolveSlide(stats, roll: roll) }
        var lowOffset = centered(stats.base ?? stats.low)
        var highOffset = centered(stats.high)
        var baseLevel = stats.base.map(mean)
        if let roll {
            lowOffset = roll.lowOffset
            highOffset = roll.highOffset
            baseLevel = mean(roll.base)
        }
        var lowLevel = (stats.low - lowOffset).min()
        var highLevel = (stats.high - highOffset).max()
        let range = highLevel - lowLevel
        if range < minRange {
            let deficit = minRange - range
            let down = min(deficit, max(0, lowLevel - (baseLevel ?? lowLevel)))
            lowLevel -= down
            highLevel += deficit - down
        }
        return FilmAnalysis(dLow: SIMD3(repeating: lowLevel) + lowOffset, dHigh: SIMD3(repeating: highLevel) + highOffset)
    }

    /// Slides: `dLow` is the white point (per channel, cast partly removed), `dHigh` a neutral black.
    static func resolveSlide(_ stats: FrameStats, roll: RollBalance?) -> FilmAnalysis {
        let offset = roll?.lowOffset ?? centered(stats.low) * slideBalance
        let whiteLevel = (stats.low - offset).min()
        let blackLevel = min(max(stats.high.max(), whiteLevel + minRange), whiteLevel + slideMaxRange)
        return FilmAnalysis(dLow: SIMD3(repeating: whiteLevel) + offset, dHigh: SIMD3(repeating: blackLevel))
    }

    static func centered(_ v: SIMD3<Float>) -> SIMD3<Float> { v - SIMD3(repeating: mean(v)) }

    static func mean(_ v: SIMD3<Float>) -> Float { (v.x + v.y + v.z) / 3 }

    static func median(_ v: [Float]) -> Float {
        let s = v.sorted()
        return s[s.count / 2]
    }

    static func pick(_ sorted: [Float], _ p: Double) -> Float {
        sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }
}
