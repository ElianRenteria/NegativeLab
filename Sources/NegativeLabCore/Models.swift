import CoreGraphics
import Foundation

public enum FilmType: String, CaseIterable, Codable, Sendable {
    case colorNegative, bwNegative, slide

    public var label: String {
        switch self {
        case .colorNegative: return "Color negative"
        case .bwNegative: return "B&W negative"
        case .slide: return "Slide (positive)"
        }
    }

    /// Slides are already positive: no inversion, and dust shows dark instead of bright.
    public var isPositive: Bool { self == .slide }
}

public enum DustStrength: String, CaseIterable, Codable, Sendable {
    case off, low, medium, high

    public var label: String { rawValue.capitalized }
}

/// Rendering character applied after the automatic conversion (film stock presets).
public struct Look: Equatable, Codable, Sendable {
    /// Multiplier on the default contrast curve.
    public var contrast: Float = 1
    /// 1 = unchanged, 0 = monochrome.
    public var saturation: Float = 1
    /// Black lift in display units, 0...0.2.
    public var fade: Float = 0
    /// Per-channel bias of dark tones, display units.
    public var shadowTint: SIMD3<Float> = .zero
    /// Per-channel bias of bright tones, display units.
    public var highlightTint: SIMD3<Float> = .zero

    public init() {}

    public static let neutral = Look()

    enum CodingKeys: String, CodingKey { case contrast, saturation, fade, shadowTint, highlightTint }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contrast = try c.decodeIfPresent(Float.self, forKey: .contrast) ?? 1
        saturation = try c.decodeIfPresent(Float.self, forKey: .saturation) ?? 1
        fade = try c.decodeIfPresent(Float.self, forKey: .fade) ?? 0
        shadowTint = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .shadowTint) ?? .zero
        highlightTint = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .highlightTint) ?? .zero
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
    public var look: Look
    public var dust: DustStrength

    public init(
        geometry: FrameGeometry, filmType: FilmType, analysis: FilmAnalysis, adjustments: Adjustments,
        look: Look = .neutral, dust: DustStrength = .off
    ) {
        self.geometry = geometry
        self.filmType = filmType
        self.analysis = analysis
        self.adjustments = adjustments
        self.look = look
        self.dust = dust
    }
}
