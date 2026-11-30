import Foundation

/// Maps negative transmittance (linear, per channel) to a linear positive value in 0...1.
///
/// Steps: density → normalize between the analysis black/white densities (this removes the
/// film base color and per-channel contrast differences) → user offsets → scene-linear light
/// → display contrast curve. The normalized value is proportional to scene log-exposure, so
/// offsets act as exposure / white-balance gains.
public struct ToneMapper: Sendable {
    public static let baseContrast: Float = 1.15
    /// Typical slope of film density against scene log-exposure.
    public static let filmGamma: Float = 0.6
    /// Limits on the scene log10 range a frame is assumed to span.
    public static let sceneRangeLimits: ClosedRange<Float> = 1.0...3.0
    /// Normalized units at full warmth/tint.
    public static let colorScale: Float = 0.05
    public static let displayGamma: Float = 2.2

    public let analysis: FilmAnalysis
    public let adjustments: Adjustments
    /// Scene log10 exposure range between the black and white points.
    public let sceneRange: Float
    private let offsets: SIMD3<Float>
    private let k: Float

    public init(analysis: FilmAnalysis, adjustments: Adjustments) {
        self.analysis = analysis
        self.adjustments = adjustments
        let w = adjustments.warmth * Self.colorScale
        let t = adjustments.tint * Self.colorScale
        let span = analysis.dHigh - analysis.dLow
        let range = (span.x + span.y + span.z) / 3 / Self.filmGamma
        sceneRange = min(max(range, Self.sceneRangeLimits.lowerBound), Self.sceneRangeLimits.upperBound)
        // One stop is log10(2) of scene exposure.
        offsets = SIMD3(repeating: adjustments.exposure * 0.30103 / sceneRange)
            + SIMD3(w, 0, -w)
            + SIMD3(t / 2, -t, t / 2)
        k = Self.baseContrast * pow(2, adjustments.contrast)
    }

    /// Symmetric S-curve on 0...1; k > 1 adds contrast, k = 1 is identity.
    public static func sCurve(_ x: Float, k: Float) -> Float {
        let c = min(max(x, 0), 1)
        return c < 0.5 ? 0.5 * pow(2 * c, k) : 1 - 0.5 * pow(2 * (1 - c), k)
    }

    /// Linear light for a normalized log-exposure value: 0 at n = 0, 1 at n = 1, and a
    /// factor of ten for every `1 / range` step in between.
    public static func sceneLinear(_ n: Float, range: Float) -> Float {
        let floor = pow(10, -range)
        let c = min(max(n, 0), 1)
        return (pow(10, -(1 - c) * range) - floor) / (1 - floor)
    }

    public func value(_ t: Float, channel c: Int) -> Float {
        let d = FilmAnalyzer.density(t)
        let range = max(analysis.dHigh[c] - analysis.dLow[c], 1e-4)
        let n = (d - analysis.dLow[c]) / range + offsets[c]
        let display = pow(Self.sceneLinear(n, range: sceneRange), 1 / Self.displayGamma)
        return pow(Self.sCurve(display, k: k), Self.displayGamma)
    }

    /// RGB float triplets sampling `value` over input 0...1, for `CIColorCurves`.
    public func lutData(size: Int = 4096) -> Data {
        var lut = [Float](repeating: 0, count: size * 3)
        for i in 0..<size {
            let t = Float(i) / Float(size - 1)
            lut[i * 3] = value(t, channel: 0)
            lut[i * 3 + 1] = value(t, channel: 1)
            lut[i * 3 + 2] = value(t, channel: 2)
        }
        return lut.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
