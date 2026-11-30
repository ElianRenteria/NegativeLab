import CoreGraphics
import XCTest
@testable import NegativeLabCore

final class FilmAnalyzerTests: XCTestCase {
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    func testUniformBufferHasEqualLowAndHigh() {
        let b = PixelBuffer(width: 40, height: 40, fill: SIMD3(0.1, 0.01, 0.001))
        let s = FilmAnalyzer.frameStats(buffer: b, region: unit, filmType: .colorNegative)
        assertClose(s.low, SIMD3(1, 2, 3), 1e-4)
        assertClose(s.high, SIMD3(1, 2, 3), 1e-4)
    }

    func testPercentilesSpanTheDensityRange() {
        // Left half transmittance 1.0 (density 0), right half 0.01 (density 2).
        var b = PixelBuffer(width: 100, height: 100, fill: SIMD3(repeating: 1))
        b.fill(PixelBox(x0: 50, y0: 0, x1: 100, y1: 100), SIMD3(repeating: 0.01))
        let s = FilmAnalyzer.frameStats(buffer: b, region: unit, filmType: .colorNegative)
        assertClose(s.low, SIMD3(repeating: 0), 1e-4)
        assertClose(s.high, SIMD3(repeating: 2), 1e-4)
    }

    func testBlackAndWhiteCollapsesChannels() {
        let b = PixelBuffer(width: 40, height: 40, fill: SIMD3(0.3, 0.2, 0.1))
        let s = FilmAnalyzer.frameStats(buffer: b, region: unit, filmType: .bwNegative)
        let d = FilmAnalyzer.density(0.2)
        assertClose(s.low, SIMD3(repeating: d), 1e-4)
    }

    func testRegionIsInsetSoBordersAreIgnored() {
        // A bright 2 px border must not reach the statistics.
        var b = PixelBuffer(width: 100, height: 100, fill: SIMD3(repeating: 1))
        b.fill(PixelBox(x0: 2, y0: 2, x1: 98, y1: 98), SIMD3(repeating: 0.1))
        let s = FilmAnalyzer.frameStats(buffer: b, region: unit, filmType: .colorNegative)
        assertClose(s.low, SIMD3(repeating: 1), 1e-4)
    }

    func testResolveWithoutRollUsesFrameStats() {
        let s = FrameStats(low: SIMD3(0.2, 0.4, 0.6), high: SIMD3(1.2, 1.5, 1.9))
        let a = FilmAnalyzer.resolve(s, roll: nil)
        assertClose(a.dLow, s.low, 1e-6)
        assertClose(a.dHigh, s.high, 1e-6)
    }

    func testRollBalanceOverridesAColorSkewedFrame() {
        let normal = FrameStats(low: SIMD3(0.2, 0.4, 0.6), high: SIMD3(1.2, 1.4, 1.6))
        // Same exposure range, but the red channel is skewed by a dominant color.
        let skewed = FrameStats(low: SIMD3(0.5, 0.4, 0.6), high: SIMD3(1.5, 1.4, 1.6))
        let roll = FilmAnalyzer.rollBalance([normal, normal, skewed])!
        let a = FilmAnalyzer.resolve(skewed, roll: roll)
        // Offsets come from the roll (-0.2, 0, +0.2); levels are placed so no channel clips.
        assertClose(a.dLow, SIMD3(0.2, 0.4, 0.6), 1e-5)
        assertClose(a.dHigh, SIMD3(1.5, 1.7, 1.9), 1e-5)
        assertClose(roll.base, SIMD3(0.2, 0.4, 0.6), 1e-6)
    }

    func testMeasuredFilmBaseSetsShadowBalance() {
        // Picture has no neutral shadows, but the rebate gives the true black color.
        let s = FrameStats(low: SIMD3(0.6, 1.15, 1.0), high: SIMD3(1.4, 1.8, 2.3), base: SIMD3(0.1, 0.4, 0.7))
        let a = FilmAnalyzer.resolve(s, roll: nil)
        assertClose(a.dLow, SIMD3(0.4, 0.7, 1.0), 1e-5)
        assertClose(a.dHigh, s.high, 1e-5)
    }

    func testRollUsesMedianMeasuredBase() {
        let a = FrameStats(low: SIMD3(0.6, 1.15, 1.0), high: SIMD3(1.4, 1.8, 2.3), base: SIMD3(0.1, 0.4, 0.7))
        let b = FrameStats(low: SIMD3(0.3, 0.6, 0.9), high: SIMD3(1.4, 1.8, 2.3), base: nil)
        let roll = FilmAnalyzer.rollBalance([a, b])!
        assertClose(roll.base, SIMD3(0.1, 0.4, 0.7), 1e-6)
        assertClose(roll.lowOffset, SIMD3(-0.3, 0, 0.3), 1e-6)
    }

    func testBaseDensityForBlackAndWhiteIsGray() {
        let d = FilmAnalyzer.baseDensity(SIMD3(0.3, 0.2, 0.1), filmType: .bwNegative)
        assertClose(d, SIMD3(repeating: FilmAnalyzer.density(0.2)), 1e-6)
    }

    func testRollBalanceIsNilForNoFrames() {
        XCTAssertNil(FilmAnalyzer.rollBalance([]))
    }

    func testFlatFrameIsNotOverStretched() {
        let s = FrameStats(low: SIMD3(repeating: 1.0), high: SIMD3(repeating: 1.2))
        let a = FilmAnalyzer.resolve(s, roll: nil)
        assertClose(a.dLow, SIMD3(repeating: 1.0), 1e-5)
        assertClose(a.dHigh, SIMD3(repeating: 1.6), 1e-5)
    }

    func testFlatFrameExtendsTowardFilmBaseFirst() {
        let s = FrameStats(low: SIMD3(repeating: 1.0), high: SIMD3(repeating: 1.2))
        let roll = RollBalance(base: SIMD3(repeating: 0.8), lowOffset: .zero, highOffset: .zero)
        let a = FilmAnalyzer.resolve(s, roll: roll)
        assertClose(a.dLow, SIMD3(repeating: 0.8), 1e-5)
        assertClose(a.dHigh, SIMD3(repeating: 1.4), 1e-5)
    }
}
