import CoreImage
import XCTest
@testable import NegativeLabCore

final class DustRemoverTests: XCTestCase {
    let params = DustRemover.Params(radius: 3, threshold: 0.2)

    /// Flat field with a 3x3 speck at (50...52, 50...52) and a 60x60 block at (110..<170).
    func field(background: Float, mark: Float) -> PixelBuffer {
        var b = PixelBuffer(width: 200, height: 200, fill: SIMD3(repeating: background))
        b.fill(PixelBox(x0: 50, y0: 50, x1: 53, y1: 53), SIMD3(repeating: mark))
        b.fill(PixelBox(x0: 110, y0: 110, x1: 170, y1: 170), SIMD3(repeating: mark))
        return b
    }

    func run(_ b: PixelBuffer, darkDust: Bool) -> PixelBuffer {
        Renderer.shared.pixelBuffer(from: DustRemover.apply(to: Renderer.shared.image(from: b), params: params, darkDust: darkDust))
    }

    func testBrightSpeckIsRemovedAndLargeFeatureKept() {
        let out = run(field(background: 0.2, mark: 1.0), darkDust: false)
        XCTAssertEqual(out.width, 200)
        assertClose(out.rgb(x: 51, y: 51), SIMD3(repeating: 0.2), 0.03)
        assertClose(out.rgb(x: 20, y: 150), SIMD3(repeating: 0.2), 0.01)
        assertClose(out.rgb(x: 140, y: 140), SIMD3(repeating: 1.0), 0.01)
        assertClose(out.rgb(x: 116, y: 140), SIMD3(repeating: 1.0), 0.02)
    }

    func testDarkSpeckIsRemovedInDarkDustMode() {
        let out = run(field(background: 0.5, mark: 0.0), darkDust: true)
        assertClose(out.rgb(x: 51, y: 51), SIMD3(repeating: 0.5), 0.04)
        assertClose(out.rgb(x: 140, y: 140), SIMD3(repeating: 0.0), 0.01)
    }

    func testBrightModeIgnoresDarkSpecks() {
        let out = run(field(background: 0.5, mark: 0.0), darkDust: false)
        assertClose(out.rgb(x: 51, y: 51), SIMD3(repeating: 0.0), 0.02)
    }

    func testFaintSpeckBelowThresholdIsKept() {
        // 0.2 -> 0.26 linear is about 0.06 in display units, under the 0.2 threshold.
        let out = run(field(background: 0.2, mark: 0.26), darkDust: false)
        assertClose(out.rgb(x: 51, y: 51), SIMD3(repeating: 0.26), 0.01)
    }

    func testOffLeavesImageUntouched() {
        let b = field(background: 0.2, mark: 1.0)
        let out = Renderer.shared.pixelBuffer(from: DustRemover.apply(to: Renderer.shared.image(from: b), strength: .off, darkDust: false))
        assertClose(out.rgb(x: 51, y: 51), SIMD3(repeating: 1.0), 1e-3)
    }

    func testParamsScaleWithImageSize() throws {
        XCTAssertNil(DustRemover.params(.off, longEdge: 6000))
        let medium = try XCTUnwrap(DustRemover.params(.medium, longEdge: 6000))
        XCTAssertEqual(medium.radius, 7.2, accuracy: 1e-6)
        let low = try XCTUnwrap(DustRemover.params(.low, longEdge: 6000))
        let high = try XCTUnwrap(DustRemover.params(.high, longEdge: 6000))
        XCTAssertLessThan(low.radius, medium.radius)
        XCTAssertLessThan(medium.radius, high.radius)
        XCTAssertGreaterThan(low.threshold, high.threshold)
        XCTAssertEqual(try XCTUnwrap(DustRemover.params(.low, longEdge: 500)).radius, 1.5, accuracy: 1e-6)
    }

    func testOverlayTintsDustRed() {
        // 2000 px long edge at high strength gives radius 3.6, enough for the 3 px speck.
        var b = PixelBuffer(width: 2000, height: 100, fill: SIMD3(repeating: 0.2))
        b.fill(PixelBox(x0: 50, y0: 50, x1: 53, y1: 53), SIMD3(repeating: 1.0))
        let out = Renderer.shared.pixelBuffer(from: DustRemover.overlay(on: Renderer.shared.image(from: b), strength: .high, darkDust: false))
        let speck = out.rgb(x: 51, y: 51)
        XCTAssertGreaterThan(speck.x, 0.5)
        XCTAssertLessThan(speck.y, 0.3)
        assertClose(out.rgb(x: 300, y: 20), SIMD3(repeating: 0.2), 0.01)
    }

    func testConverterAppliesDustRemovalWhenEnabled() {
        // Negative: dust blocks light, so it is a DARK speck on the scan and bright on the positive.
        var b = PixelBuffer(width: 2000, height: 100, fill: SIMD3(repeating: 0.2))
        b.fill(PixelBox(x0: 50, y0: 50, x1: 53, y1: 53), SIMD3(repeating: 0.001))
        let analysis = FilmAnalysis(dLow: SIMD3(repeating: 0.2), dHigh: SIMD3(repeating: 1.4))
        var spec = FrameSpec(geometry: FrameGeometry(crop: CGRect(x: 0, y: 0, width: 1, height: 1)),
                             filmType: .colorNegative, analysis: analysis, adjustments: Adjustments())
        let image = Renderer.shared.image(from: b)
        let dusty = Renderer.shared.pixelBuffer(from: NegativeConverter.positive(from: image, spec: spec))
        spec.dust = .high
        let clean = Renderer.shared.pixelBuffer(from: NegativeConverter.positive(from: image, spec: spec))
        XCTAssertGreaterThan(dusty.rgb(x: 51, y: 51).y, 0.9)
        XCTAssertEqual(clean.rgb(x: 51, y: 51).y, clean.rgb(x: 300, y: 20).y, accuracy: 0.03)
    }
}
