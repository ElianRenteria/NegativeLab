import Foundation

/// Maps negative transmittance (linear, per channel) to a linear positive value in 0...1.
///
/// Steps: density → normalize between the analysis black/white densities → user offsets
/// → S-curve → display gamma decode. The normalized value behaves like a log-encoded
/// image, so offsets act as exposure / white-balance gains.
public struct ToneMapper: Sendable {
    public static let baseContrast: Float = 1.15
    /// Normalized units per stop of exposure adjustment.
    public static let exposureScale: Float = 0.15
    /// Normalized units at full warmth/tint.
    public static let colorScale: Float = 0.05
    public static let displayGamma: Float = 2.2

    public let analysis: FilmAnalysis
    public let adjustments: Adjustments
    private let offsets: SIMD3<Float>
    private let k: Float

    public init(analysis: FilmAnalysis, adjustments: Adjustments) {
        self.analysis = analysis
        self.adjustments = adjustments
        let w = adjustments.warmth * Self.colorScale
        let t = adjustments.tint * Self.colorScale
        offsets = SIMD3(repeating: adjustments.exposure * Self.exposureScale)
            + SIMD3(w, 0, -w)
            + SIMD3(t / 2, -t, t / 2)
        k = Self.baseContrast * pow(2, adjustments.contrast)
    }

    /// Symmetric S-curve on 0...1; k > 1 adds contrast, k = 1 is identity.
    public static func sCurve(_ x: Float, k: Float) -> Float {
        let c = min(max(x, 0), 1)
        return c < 0.5 ? 0.5 * pow(2 * c, k) : 1 - 0.5 * pow(2 * (1 - c), k)
    }

    public func value(_ t: Float, channel c: Int) -> Float {
        let d = FilmAnalyzer.density(t)
        let range = max(analysis.dHigh[c] - analysis.dLow[c], 1e-4)
        let n = (d - analysis.dLow[c]) / range + offsets[c]
        return pow(Self.sCurve(n, k: k), Self.displayGamma)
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
