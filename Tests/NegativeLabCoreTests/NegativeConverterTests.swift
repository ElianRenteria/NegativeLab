import CoreImage
import XCTest
@testable import NegativeLabCore

final class NegativeConverterTests: XCTestCase {
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    let base = SIMD3<Float>(0.8, 0.5, 0.3)

    /// Three vertical strips at 0, 0.5 and 1.0 density above an orange film base.
    func stripNegative() -> PixelBuffer {
        var b = PixelBuffer(width: 30, height: 10, fill: base)
        b.fill(PixelBox(x0: 10, y0: 0, x1: 20, y1: 10), base * pow(10, -0.5))
        b.fill(PixelBox(x0: 20, y0: 0, x1: 30, y1: 10), base * pow(10, -1.0))
        return b
    }

    func analysis() -> FilmAnalysis {
        let d = SIMD3<Float>(FilmAnalyzer.density(base.x), FilmAnalyzer.density(base.y), FilmAnalyzer.density(base.z))
        return FilmAnalysis(dLow: d, dHigh: d + SIMD3(repeating: 1))
    }

    func render(_ b: PixelBuffer, _ spec: FrameSpec) -> PixelBuffer {
        Renderer.shared.pixelBuffer(from: NegativeConverter.positive(from: Renderer.shared.image(from: b), spec: spec))
    }

    func testOrangeNegativeBecomesNeutralGrayScale() {
        let spec = FrameSpec(geometry: FrameGeometry(crop: unit), filmType: .colorNegative, analysis: analysis(), adjustments: Adjustments())
        let out = render(stripNegative(), spec)
        XCTAssertEqual(out.width, 30)
        assertClose(out.rgb(x: 5, y: 5), SIMD3(repeating: 0), 5e-3)
        let mid = ToneMapper(analysis: analysis(), adjustments: Adjustments()).value(base.x * pow(10, -0.5), channel: 0)
        XCTAssertGreaterThan(mid, 0.05)
        assertClose(out.rgb(x: 15, y: 5), SIMD3(repeating: mid), 5e-3)
        assertClose(out.rgb(x: 25, y: 5), SIMD3(repeating: 1), 5e-3)
    }

    func testBlackAndWhiteOutputIsGray() {
        let b = PixelBuffer(width: 10, height: 10, fill: SIMD3(0.3, 0.2, 0.1))
        let d = FilmAnalyzer.density(0.2)
        let a = FilmAnalysis(dLow: SIMD3(repeating: d - 0.5), dHigh: SIMD3(repeating: d + 0.5))
        let spec = FrameSpec(geometry: FrameGeometry(crop: unit), filmType: .bwNegative, analysis: a, adjustments: Adjustments())
        let p = render(b, spec).rgb(x: 5, y: 5)
        XCTAssertEqual(p.x, p.y, accuracy: 2e-3)
        XCTAssertEqual(p.y, p.z, accuracy: 2e-3)
        XCTAssertEqual(p.x, ToneMapper(analysis: a, adjustments: Adjustments()).value(0.2, channel: 0), accuracy: 5e-3)
    }

    func testCropUsesTopLeftUnitCoordinates() {
        var b = PixelBuffer(width: 20, height: 10, fill: SIMD3(repeating: 0.1))
        b.fill(PixelBox(x0: 10, y0: 0, x1: 20, y1: 5), SIMD3(repeating: 0.9)) // top-right quadrant
        let cropped = NegativeConverter.crop(Renderer.shared.image(from: b), unit: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        XCTAssertEqual(cropped.extent, CGRect(x: 0, y: 0, width: 10, height: 5))
        assertClose(Renderer.shared.pixelBuffer(from: cropped).rgb(x: 4, y: 2), SIMD3(repeating: 0.9), 1e-3)
    }

    func testQuarterTurnIsClockwise() {
        // Left half bright. After one clockwise turn the bright half is on top.
        var b = PixelBuffer(width: 20, height: 10, fill: SIMD3(repeating: 0.1))
        b.fill(PixelBox(x0: 0, y0: 0, x1: 10, y1: 10), SIMD3(repeating: 0.9))
        var g = FrameGeometry(crop: unit)
        g.quarterTurns = 1
        let turned = NegativeConverter.orient(Renderer.shared.image(from: b), geometry: g)
        XCTAssertEqual(turned.extent, CGRect(x: 0, y: 0, width: 10, height: 20))
        let out = Renderer.shared.pixelBuffer(from: turned)
        assertClose(out.rgb(x: 5, y: 2), SIMD3(repeating: 0.9), 1e-3)
        assertClose(out.rgb(x: 5, y: 17), SIMD3(repeating: 0.1), 1e-3)
    }

    func testHorizontalFlip() {
        var b = PixelBuffer(width: 20, height: 10, fill: SIMD3(repeating: 0.1))
        b.fill(PixelBox(x0: 0, y0: 0, x1: 10, y1: 10), SIMD3(repeating: 0.9))
        var g = FrameGeometry(crop: unit)
        g.flipH = true
        let out = Renderer.shared.pixelBuffer(from: NegativeConverter.orient(Renderer.shared.image(from: b), geometry: g))
        assertClose(out.rgb(x: 15, y: 5), SIMD3(repeating: 0.9), 1e-3)
        assertClose(out.rgb(x: 4, y: 5), SIMD3(repeating: 0.1), 1e-3)
    }
}
