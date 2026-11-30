import CoreGraphics
import Foundation

/// Density percentiles of one frame, per channel, as absolute density (-log10 transmittance).
public struct FrameStats: Equatable, Codable, Sendable {
    public var low: SIMD3<Float>
    public var high: SIMD3<Float>

    public init(low: SIMD3<Float>, high: SIMD3<Float>) {
        self.low = low
        self.high = high
    }
}

/// Color balance shared by every frame of a roll.
public struct RollBalance: Equatable, Sendable {
    /// Film base density per channel: the lowest density seen anywhere on the roll.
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

    public static func density(_ t: Float) -> Float {
        -log10(max(t, minTransmittance))
    }

    public static func frameStats(buffer b: PixelBuffer, region: CGRect, filmType: FilmType) -> FrameStats {
        let inner = region.insetBy(dx: region.width * analysisInset, dy: region.height * analysisInset)
        let box = b.box(forUnit: inner)
        let count = box.width * box.height
        guard count > 0 else { return FrameStats(low: .zero, high: SIMD3(repeating: 1)) }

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
        return FrameStats(low: low, high: high)
    }

    public static func rollBalance(_ stats: [FrameStats]) -> RollBalance? {
        guard !stats.isEmpty else { return nil }
        var base = SIMD3<Float>()
        var lowOffset = SIMD3<Float>()
        var highOffset = SIMD3<Float>()
        for c in 0..<3 {
            base[c] = stats.map { $0.low[c] }.min()!
            lowOffset[c] = median(stats.map { $0.low[c] - mean($0.low) })
            highOffset[c] = median(stats.map { $0.high[c] - mean($0.high) })
        }
        return RollBalance(base: base, lowOffset: lowOffset, highOffset: highOffset)
    }

    public static func resolve(_ stats: FrameStats, roll: RollBalance?) -> FilmAnalysis {
        let frameLow = mean(stats.low)
        let frameHigh = mean(stats.high)
        var dLow = stats.low
        var dHigh = stats.high
        var baseMean = frameLow
        if let roll {
            dLow = SIMD3(repeating: frameLow) + roll.lowOffset
            dHigh = SIMD3(repeating: frameHigh) + roll.highOffset
            baseMean = min(frameLow, mean(roll.base))
        }
        let range = frameHigh - frameLow
        if range < minRange {
            let deficit = minRange - range
            let down = min(deficit, frameLow - baseMean)
            dLow -= SIMD3(repeating: down)
            dHigh += SIMD3(repeating: deficit - down)
        }
        return FilmAnalysis(dLow: dLow, dHigh: dHigh)
    }

    static func mean(_ v: SIMD3<Float>) -> Float { (v.x + v.y + v.z) / 3 }

    static func median(_ v: [Float]) -> Float {
        let s = v.sorted()
        return s[s.count / 2]
    }

    static func pick(_ sorted: [Float], _ p: Double) -> Float {
        sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }
}
