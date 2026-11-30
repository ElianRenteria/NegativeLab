import XCTest
@testable import NegativeLabCore

final class ToneMapperTests: XCTestCase {
    let analysis = FilmAnalysis(dLow: SIMD3(0.2, 0.4, 0.6), dHigh: SIMD3(1.2, 1.4, 1.6))

    func transmittance(_ density: Float) -> Float { pow(10, -density) }

    func testEndpointsMapToBlackAndWhite() {
        let m = ToneMapper(analysis: analysis, adjustments: Adjustments())
        for c in 0..<3 {
            XCTAssertEqual(m.value(transmittance(analysis.dLow[c]), channel: c), 0, accuracy: 1e-4)
            XCTAssertEqual(m.value(transmittance(analysis.dHigh[c]), channel: c), 1, accuracy: 1e-4)
        }
    }

    func testMidDensityIsNeutralAcrossChannels() {
        let m = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let mids = (0..<3).map { m.value(transmittance((analysis.dLow[$0] + analysis.dHigh[$0]) / 2), channel: $0) }
        XCTAssertEqual(mids[0], mids[1], accuracy: 1e-4)
        XCTAssertEqual(mids[1], mids[2], accuracy: 1e-4)
        XCTAssertEqual(mids[0], pow(0.5, ToneMapper.displayGamma), accuracy: 1e-3)
    }

    func testDenserNegativeIsBrighterPositive() {
        let m = ToneMapper(analysis: analysis, adjustments: Adjustments())
        var previous: Float = 2
        for i in 1...50 {
            let v = m.value(Float(i) / 50, channel: 0)
            XCTAssertLessThanOrEqual(v, previous)
            previous = v
        }
    }

    func testExposureBrightens() {
        var adj = Adjustments()
        let t = transmittance(0.7)
        let before = ToneMapper(analysis: analysis, adjustments: adj).value(t, channel: 0)
        adj.exposure = 1
        XCTAssertGreaterThan(ToneMapper(analysis: analysis, adjustments: adj).value(t, channel: 0), before)
    }

    func testContrastDarkensShadowsAndBrightensHighlights() {
        var adj = Adjustments()
        adj.contrast = 1
        let flat = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let punchy = ToneMapper(analysis: analysis, adjustments: adj)
        XCTAssertLessThan(punchy.value(transmittance(0.45), channel: 0), flat.value(transmittance(0.45), channel: 0))
        XCTAssertGreaterThan(punchy.value(transmittance(0.95), channel: 0), flat.value(transmittance(0.95), channel: 0))
    }

    func testWarmthRaisesRedAndLowersBlue() {
        var adj = Adjustments()
        adj.warmth = 1
        let neutral = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let warm = ToneMapper(analysis: analysis, adjustments: adj)
        XCTAssertGreaterThan(warm.value(transmittance(0.7), channel: 0), neutral.value(transmittance(0.7), channel: 0))
        XCTAssertLessThan(warm.value(transmittance(1.1), channel: 2), neutral.value(transmittance(1.1), channel: 2))
    }

    func testTintLowersGreen() {
        var adj = Adjustments()
        adj.tint = 1
        let neutral = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let magenta = ToneMapper(analysis: analysis, adjustments: adj)
        XCTAssertLessThan(magenta.value(transmittance(0.9), channel: 1), neutral.value(transmittance(0.9), channel: 1))
    }

    func testLutMatchesValueFunction() {
        let m = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let size = 256
        let data = m.lutData(size: size)
        XCTAssertEqual(data.count, size * 3 * MemoryLayout<Float>.size)
        let floats = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        for i in [0, 1, 37, 128, 255] {
            let t = Float(i) / Float(size - 1)
            for c in 0..<3 {
                XCTAssertEqual(floats[i * 3 + c], m.value(t, channel: c), accuracy: 1e-6)
            }
        }
    }

    func testSCurveIsSymmetricAndFixedAtEnds() {
        XCTAssertEqual(ToneMapper.sCurve(0, k: 1.5), 0, accuracy: 1e-6)
        XCTAssertEqual(ToneMapper.sCurve(1, k: 1.5), 1, accuracy: 1e-6)
        XCTAssertEqual(ToneMapper.sCurve(0.5, k: 1.5), 0.5, accuracy: 1e-6)
        XCTAssertEqual(ToneMapper.sCurve(0.3, k: 1.5) + ToneMapper.sCurve(0.7, k: 1.5), 1, accuracy: 1e-5)
    }
}
