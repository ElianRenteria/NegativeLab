import CoreGraphics
import Foundation

public enum FilmType: String, CaseIterable, Codable, Sendable {
    case colorNegative, bwNegative

    public var label: String {
        switch self {
        case .colorNegative: return "Color negative"
        case .bwNegative: return "B&W negative"
        }
    }
}

public enum FrameFormat: String, CaseIterable, Codable, Sendable {
    case full, half

    public var label: String { self == .full ? "Full frame" : "Half frame" }
}

/// User corrections applied on top of the automatic conversion.
public struct Adjustments: Equatable, Codable, Sendable {
    /// Stops, -2...2.
    public var exposure: Float = 0
    /// -1...1.
    public var contrast: Float = 0
    /// -1 (cool) ... 1 (warm).
    public var warmth: Float = 0
    /// -1 (green) ... 1 (magenta).
    public var tint: Float = 0

    public init() {}
}

/// Where a frame sits in its source scan and how it is turned for output.
public struct FrameGeometry: Equatable, Codable, Sendable {
    /// Unit rectangle in the source image, top-left origin.
    public var crop: CGRect
    /// Clockwise quarter turns, 0...3. Applied after flips.
    public var quarterTurns: Int = 0
    public var flipH = false
    public var flipV = false

    public init(crop: CGRect) { self.crop = crop }
}

/// Per-channel density (-log10 transmittance) mapped to positive black and white.
public struct FilmAnalysis: Equatable, Codable, Sendable {
    public var dLow: SIMD3<Float>
    public var dHigh: SIMD3<Float>

    public init(dLow: SIMD3<Float>, dHigh: SIMD3<Float>) {
        self.dLow = dLow
        self.dHigh = dHigh
    }
}

/// Everything needed to render one output frame from its linear source image.
public struct FrameSpec: Equatable, Sendable {
    public var geometry: FrameGeometry
    public var filmType: FilmType
    public var analysis: FilmAnalysis
    public var adjustments: Adjustments

    public init(geometry: FrameGeometry, filmType: FilmType, analysis: FilmAnalysis, adjustments: Adjustments) {
        self.geometry = geometry
        self.filmType = filmType
        self.analysis = analysis
        self.adjustments = adjustments
    }
}
