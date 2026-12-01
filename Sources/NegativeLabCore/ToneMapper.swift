import Foundation

/// Maps scan transmittance (linear, per channel) to a linear positive value in 0...1.
///
/// Negatives: density → normalize between the analysis black/white densities (this removes the
/// film base color and per-channel contrast differences) → user offsets → scene-linear light
/// → display contrast curve → look. The normalized value is proportional to scene
/// log-exposure, so offsets act as exposure / white-balance gains.
///
/// Slides: the transmittance already is the picture, so it is only scaled between the
/// analysis black and white points before the display curve and look.
public struct ToneMapper: Sendable {
    public static let baseContrast: Float = 1.15
    /// Slides already carry their final contrast.
    public static let slideContrast: Float = 1.0
    /// Typical slope of negative film density against scene log-exposure.
    public static let filmGamma: Float = 0.6
    /// Limits on the scene log10 range a negative frame is assumed to span.
    public static let sceneRangeLimits: ClosedRange<Float> = 1.0...3.0
    /// Normalized units at full warmth/tint (negatives).
    public static let colorScale: Float = 0.05
    /// Stops at full warmth/tint (slides).
    public static let slideColorStops: Float = 0.25
    public static let displayGamma: Float = 2.2

    public let analysis: FilmAnalysis
    public let adjustments: Adjustments
    public let filmType: FilmType
    public let look: Look
    /// Scene log10 exposure range between the black and white points (negatives).
    public let sceneRange: Float
    /// Negatives: normalized log units. Slides: stops.
    private let offsets: SIMD3<Float>
    private let k: Float
    private let white: SIMD3<Float>
    private let black: SIMD3<Float>

    public init(analysis: FilmAnalysis, adjustments: Adjustments, filmType: FilmType = .colorNegative, look: Look = .neutral) {
        self.analysis = analysis
        self.adjustments = adjustments
        self.filmType = filmType
        self.look = look

        let span = analysis.dHigh - analysis.dLow
        let range = (span.x + span.y + span.z) / 3 / Self.filmGamma
        sceneRange = min(max(range, Self.sceneRangeLimits.lowerBound), Self.sceneRangeLimits.upperBound)

        let w = adjustments.warmth
        let t = adjustments.tint
        let balance = SIMD3(w, 0, -w) + SIMD3(t / 2, -t, t / 2)
        if filmType.isPositive {
            offsets = SIMD3(repeating: adjustments.exposure) + balance * Self.slideColorStops
        } else {
            // One stop is log10(2) of scene exposure.
            offsets = SIMD3(repeating: adjustments.exposure * 0.30103 / sceneRange) + balance * Self.colorScale
        }
        k = (filmType.isPositive ? Self.slideContrast : Self.baseContrast) * look.contrast * pow(2, adjustments.contrast)
        white = SIMD3(pow(10, -analysis.dLow.x), pow(10, -analysis.dLow.y), pow(10, -analysis.dLow.z))
        black = SIMD3(pow(10, -analysis.dHigh.x), pow(10, -analysis.dHigh.y), pow(10, -analysis.dHigh.z))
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

    /// Applies a look to a display-encoded value. Tints peak in the lower / upper third of
    /// the tonal range and leave pure black and white untouched; fade lifts black.
    public static func applyLook(_ v: Float, look: Look, channel c: Int) -> Float {
        let shadowWeight = 6.75 * v * (1 - v) * (1 - v)
        let highlightWeight = 6.75 * v * v * (1 - v)
        let tinted = v + look.shadowTint[c] * shadowWeight + look.highlightTint[c] * highlightWeight
        return min(max(look.fade + (1 - look.fade) * tinted, 0), 1)
    }

    public func value(_ t: Float, channel c: Int) -> Float {
        let linear: Float
        if filmType.isPositive {
            let scaled = (t * pow(2, offsets[c]) - black[c]) / max(white[c] - black[c], 1e-6)
            linear = min(max(scaled, 0), 1)
        } else {
            let d = FilmAnalyzer.density(t)
            let range = max(analysis.dHigh[c] - analysis.dLow[c], 1e-4)
            linear = Self.sceneLinear((d - analysis.dLow[c]) / range + offsets[c], range: sceneRange)
        }
        let display = Self.sCurve(pow(linear, 1 / Self.displayGamma), k: k)
        return pow(Self.applyLook(display, look: look, channel: c), Self.displayGamma)
    }

    /// Warmth and tint that render `sample` (scan transmittance of something that should be
    /// gray) as neutral. Call on a mapper whose own warmth and tint are zero.
    public func neutralBalance(for sample: SIMD3<Float>) -> (warmth: Float, tint: Float) {
        var level = SIMD3<Float>()
        let scale: Float
        if filmType.isPositive {
            for c in 0..<3 { level[c] = log2(max(sample[c], FilmAnalyzer.minTransmittance) / max(white[c], 1e-6)) }
            scale = Self.slideColorStops
        } else {
            for c in 0..<3 {
                let range = max(analysis.dHigh[c] - analysis.dLow[c], 1e-4)
                level[c] = (FilmAnalyzer.density(sample[c]) - analysis.dLow[c]) / range
            }
            scale = Self.colorScale
        }
        // Offsets are scale * (w + t/2, -t, -w + t/2); solve for red and blue to meet green.
        let a = level.y - level.x
        let b = level.y - level.z
        return (warmth: (a - b) / (2 * scale), tint: (a + b) / (3 * scale))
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
