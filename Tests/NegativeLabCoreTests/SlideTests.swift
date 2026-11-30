import CoreGraphics
import XCTest
@testable import NegativeLabCore

final class SlideTests: XCTestCase {
    let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    func testSlideWhitePointIsPulledHalfwayToNeutralAndBlackIsNeutral() {
        let s = FrameStats(low: SIMD3(0.1, 0.2, 0.3), high: SIMD3(2.0, 2.2, 2.5))
        let a = FilmAnalyzer.resolve(s, roll: nil, filmType: .slide)
        assertClose(a.dLow, SIMD3(0.10, 0.15, 0.20), 1e-5)
        assertClose(a.dHigh, SIMD3(repeating: 2.5), 1e-5)
    }

    func testSlideBlackPointRangeIsBounded() {
        let dense = FrameStats(low: SIMD3(repeating: 0.1), high: SIMD3(repeating: 4.5))
        assertClose(FilmAnalyzer.resolve(dense, roll: nil, filmType: .slide).dHigh, SIMD3(repeating: 3.1), 1e-5)
        let flat = FrameStats(low: SIMD3(repeating: 0.1), high: SIMD3(repeating: 0.2))
        assertClose(FilmAnalyzer.resolve(flat, roll: nil, filmType: .slide).dHigh, SIMD3(repeating: 0.7), 1e-5)
    }

    func testSlideRollSharesWhiteBalance() {
        let a = FrameStats(low: SIMD3(0.1, 0.2, 0.3), high: SIMD3(repeating: 2))
        let odd = FrameStats(low: SIMD3(0.4, 0.2, 0.3), high: SIMD3(repeating: 2))
        let roll = FilmAnalyzer.rollBalance([a, a, odd], filmType: .slide)!
        assertClose(roll.lowOffset, SIMD3(-0.05, 0, 0.05), 1e-6)
        assertClose(roll.highOffset, .zero, 1e-6)
        let resolved = FilmAnalyzer.resolve(odd, roll: roll, filmType: .slide)
        XCTAssertEqual(resolved.dLow.z - resolved.dLow.x, 0.1, accuracy: 1e-5)
    }

    func testSlideToneIsNotInverted() {
        let analysis = FilmAnalysis(dLow: SIMD3(repeating: 0.1), dHigh: SIMD3(repeating: 2.5))
        let m = ToneMapper(analysis: analysis, adjustments: Adjustments(), filmType: .slide)
        XCTAssertEqual(m.value(pow(10, -0.1), channel: 0), 1, accuracy: 1e-4)
        XCTAssertEqual(m.value(pow(10, -2.5), channel: 0), 0, accuracy: 1e-4)
        var previous: Float = -1
        for i in 0...40 {
            let v = m.value(Float(i) / 50, channel: 1)
            XCTAssertGreaterThanOrEqual(v, previous)
            previous = v
        }
    }

    func testSlideExposureAndWarmth() {
        let analysis = FilmAnalysis(dLow: SIMD3(repeating: 0.1), dHigh: SIMD3(repeating: 2.5))
        var adj = Adjustments()
        let base = ToneMapper(analysis: analysis, adjustments: adj, filmType: .slide)
        adj.exposure = 1
        XCTAssertGreaterThan(ToneMapper(analysis: analysis, adjustments: adj, filmType: .slide).value(0.2, channel: 0), base.value(0.2, channel: 0))
        adj = Adjustments()
        adj.warmth = 1
        let warm = ToneMapper(analysis: analysis, adjustments: adj, filmType: .slide)
        XCTAssertGreaterThan(warm.value(0.2, channel: 0), base.value(0.2, channel: 0))
        XCTAssertLessThan(warm.value(0.2, channel: 2), base.value(0.2, channel: 2))
    }

    func testSlideFrameDetectionKeepsBrightEdges() {
        // No rebate: the picture meets the dark holder. Its left third is bright.
        let scan = TestSupport.scan(rebate: 0, image: { x, y in
            x < 110 ? SIMD3(repeating: 0.8) : SIMD3(repeating: TestSupport.pattern(x, y))
        })
        let d = FrameDetector.detectFrame(in: scan, positive: true)
        XCTAssertTrue(d.confident)
        XCTAssertNil(d.base)
        XCTAssertEqual(d.frame.minX, 20.0 / 300.0, accuracy: 0.012)
        XCTAssertEqual(d.frame.maxX, 280.0 / 300.0, accuracy: 0.012)
    }

    func testSlideHalfFrameGapIsDark() {
        var b = PixelBuffer(width: 400, height: 200, fill: .zero)
        for y in 0..<200 {
            for x in 0..<400 {
                let inGap = x >= 216 && x < 224
                b.setRGB(x: x, y: y, SIMD3(repeating: inGap ? 0.004 : TestSupport.pattern(x, y) + 0.3))
            }
        }
        let s = FrameDetector.splitHalfFrame(in: b, frame: whole, positive: true)
        XCTAssertTrue(s.confident)
        XCTAssertEqual(s.position, 0.55, accuracy: 0.006)
        // A negative-style search finds no bright gap here.
        XCTAssertFalse(FrameDetector.splitHalfFrame(in: b, frame: whole).confident)
    }

    func testSlideScanConvertsWithoutInversion() throws {
        let levels: [Float] = [0.06, 0.15, 0.45, 0.9]
        let cast = SIMD3<Float>(1.0, 0.9, 0.8)
        let scan = TestSupport.scan(rebate: 0, image: { x, _ in cast * levels[min(3, (x - 20) * 4 / 260)] })
        let url = TestSupport.tempDir().appendingPathComponent("slide.tif")
        try TestSupport.writeTIFF(scan, to: url)

        let analysis = try Pipeline.analyze(url: url, format: .full, filmType: .slide)
        XCTAssertEqual(analysis.frames.count, 1)
        XCTAssertNil(analysis.frames[0].stats.base)
        let resolved = Pipeline.resolveAll([analysis.frames[0].stats], rollConsistency: true, filmType: .slide)
        let spec = FrameSpec(geometry: FrameGeometry(crop: analysis.frames[0].crop), filmType: .slide,
                             analysis: resolved[0], adjustments: Adjustments())
        let out = Renderer.shared.pixelBuffer(from: NegativeConverter.positive(from: analysis.proxy, spec: spec))
        var previous: Float = -1
        for bar in 0..<4 {
            let p = out.rgb(x: out.width * (2 * bar + 1) / 8, y: out.height / 2)
            XCTAssertGreaterThan(p.y, previous, "bar \(bar) brighter than the one before")
            previous = p.y
        }
        // Brightest bar: the warm cast is reduced but not removed.
        let top = out.rgb(x: out.width * 7 / 8, y: out.height / 2)
        XCTAssertGreaterThan(top.x, top.z)
        XCTAssertGreaterThan(top.z / top.x, 0.8)
        XCTAssertGreaterThan(top.x, 0.85)
    }
}
