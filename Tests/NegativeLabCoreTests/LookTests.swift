import CoreImage
import XCTest
@testable import NegativeLabCore

final class LookTests: XCTestCase {
    func testNeutralLookIsIdentity() {
        for v in [0, 0.2, 0.5, 0.8, 1] as [Float] {
            XCTAssertEqual(ToneMapper.applyLook(v, look: .neutral, channel: 0), v, accuracy: 1e-6)
        }
    }

    func testFadeLiftsBlackOnly() {
        var look = Look()
        look.fade = 0.1
        XCTAssertEqual(ToneMapper.applyLook(0, look: look, channel: 0), 0.1, accuracy: 1e-6)
        XCTAssertEqual(ToneMapper.applyLook(1, look: look, channel: 0), 1, accuracy: 1e-6)
    }

    func testTintsPeakInTheirThirdAndLeaveEndsAlone() {
        var look = Look()
        look.shadowTint = SIMD3(0.02, 0, 0)
        look.highlightTint = SIMD3(0, 0, -0.02)
        XCTAssertEqual(ToneMapper.applyLook(1.0 / 3, look: look, channel: 0), 1.0 / 3 + 0.02, accuracy: 1e-5)
        XCTAssertEqual(ToneMapper.applyLook(2.0 / 3, look: look, channel: 2), 2.0 / 3 - 0.02, accuracy: 1e-5)
        XCTAssertEqual(ToneMapper.applyLook(1.0 / 3, look: look, channel: 1), 1.0 / 3, accuracy: 1e-6)
        for c in 0..<3 {
            XCTAssertEqual(ToneMapper.applyLook(0, look: look, channel: c), 0, accuracy: 1e-6)
            XCTAssertEqual(ToneMapper.applyLook(1, look: look, channel: c), 1, accuracy: 1e-6)
        }
    }

    func testLookContrastSteepensTheCurve() {
        let analysis = FilmAnalysis(dLow: SIMD3(repeating: 0.2), dHigh: SIMD3(repeating: 1.4))
        var look = Look()
        look.contrast = 1.2
        let plain = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let punchy = ToneMapper(analysis: analysis, adjustments: Adjustments(), look: look)
        let shadow = pow(10, -0.5) as Float
        XCTAssertLessThan(punchy.value(shadow, channel: 0), plain.value(shadow, channel: 0))
    }

    func testSaturationMatrix() {
        let b = PixelBuffer(width: 8, height: 8, fill: SIMD3(0.8, 0.2, 0.1))
        let image = Renderer.shared.image(from: b)
        let gray = Renderer.shared.pixelBuffer(from: NegativeConverter.saturate(image, amount: 0)).rgb(x: 4, y: 4)
        let luma = 0.2627 * 0.8 + 0.6780 * 0.2 + 0.0593 * 0.1 as Float
        assertClose(gray, SIMD3(repeating: luma), 2e-3)
        let same = Renderer.shared.pixelBuffer(from: NegativeConverter.saturate(image, amount: 1)).rgb(x: 4, y: 4)
        assertClose(same, SIMD3(0.8, 0.2, 0.1), 2e-3)
        let more = Renderer.shared.pixelBuffer(from: NegativeConverter.saturate(image, amount: 1.5)).rgb(x: 4, y: 4)
        XCTAssertGreaterThan(more.x, 0.8)
        XCTAssertLessThan(more.z, 0.1)
    }

    func testPresetCatalog() {
        XCTAssertEqual(FilmPresets.all.count, 15, "embedded preset JSON must decode")
        XCTAssertEqual(Set(FilmPresets.all.map(\.id)).count, 15)
        for film in FilmType.allCases {
            let list = FilmPresets.presets(for: film)
            XCTAssertEqual(list.first?.id, FilmPresets.neutralID)
            XCTAssertEqual(list.first?.look, Look.neutral)
            XCTAssertGreaterThan(list.count, 3)
            XCTAssertTrue(list.allSatisfy { $0.film == film })
        }
        XCTAssertEqual(FilmPresets.presets(for: .colorNegative).count, 9)
    }

    func testPresetLookup() {
        XCTAssertEqual(FilmPresets.look(id: "ektar100", film: .colorNegative).saturation, 1.22, accuracy: 1e-6)
        XCTAssertEqual(FilmPresets.look(id: "ektar100", film: .slide), .neutral)
        XCTAssertEqual(FilmPresets.look(id: "nope", film: .colorNegative), .neutral)
        XCTAssertEqual(FilmPresets.look(id: nil, film: .bwNegative), .neutral)
    }

    func testPresetValuesStaySubtle() {
        for p in FilmPresets.all {
            XCTAssertTrue((0.8...1.3).contains(p.look.contrast), p.id)
            XCTAssertTrue((0.7...1.4).contains(p.look.saturation), p.id)
            XCTAssertTrue((0...0.05).contains(p.look.fade), p.id)
            for c in 0..<3 {
                XCTAssertLessThanOrEqual(abs(p.look.shadowTint[c]), 0.03, p.id)
                XCTAssertLessThanOrEqual(abs(p.look.highlightTint[c]), 0.03, p.id)
            }
        }
    }
}
