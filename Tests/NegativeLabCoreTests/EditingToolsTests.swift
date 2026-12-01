import CoreGraphics
import CoreImage
import XCTest
@testable import NegativeLabCore

final class EditingToolsTests: XCTestCase {
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    let analysis = FilmAnalysis(dLow: SIMD3(0.2, 0.4, 0.6), dHigh: SIMD3(1.2, 1.5, 1.9))

    func testNeutralBalanceMakesACastSampleGray() {
        // A sample that currently renders with a strong cast.
        let sample = SIMD3<Float>(pow(10, -0.75), pow(10, -0.85), pow(10, -1.35))
        var adj = Adjustments()
        adj.exposure = 0.3
        let before = ToneMapper(analysis: analysis, adjustments: adj)
        XCTAssertGreaterThan(abs(before.value(sample.x, channel: 0) - before.value(sample.z, channel: 2)), 0.02)

        let balance = before.neutralBalance(for: sample)
        adj.warmth = balance.warmth
        adj.tint = balance.tint
        let after = ToneMapper(analysis: analysis, adjustments: adj)
        let v = (0..<3).map { after.value(sample[$0], channel: $0) }
        XCTAssertEqual(v[0], v[1], accuracy: 1e-4)
        XCTAssertEqual(v[1], v[2], accuracy: 1e-4)
    }

    func testNeutralBalanceIsZeroForAnAlreadyNeutralSample() {
        let sample = SIMD3<Float>(pow(10, -0.7), pow(10, -0.95), pow(10, -1.25)) // mid density in every channel
        let b = ToneMapper(analysis: analysis, adjustments: Adjustments()).neutralBalance(for: sample)
        XCTAssertEqual(b.warmth, 0, accuracy: 1e-3)
        XCTAssertEqual(b.tint, 0, accuracy: 1e-3)
    }

    func testNeutralBalanceForSlides() {
        let slide = FilmAnalysis(dLow: SIMD3(repeating: 0.05), dHigh: SIMD3(repeating: 3.0))
        let sample = SIMD3<Float>(0.40, 0.30, 0.22) // warm cast
        var adj = Adjustments()
        let b = ToneMapper(analysis: slide, adjustments: adj, filmType: .slide).neutralBalance(for: sample)
        XCTAssertLessThan(b.warmth, 0, "a warm cast needs cooling")
        adj.warmth = b.warmth
        adj.tint = b.tint
        let after = ToneMapper(analysis: slide, adjustments: adj, filmType: .slide)
        let v = (0..<3).map { after.value(sample[$0], channel: $0) }
        XCTAssertEqual(v[0], v[1], accuracy: 0.01)
        XCTAssertEqual(v[1], v[2], accuracy: 0.01)
    }

    func testSourcePointMatchesOrientForEveryGeometry() {
        // One bright pixel in the scan; find it after crop/flip/turn and map it back.
        let marker = (x: 13, y: 7)
        var b = PixelBuffer(width: 40, height: 20, fill: SIMD3(repeating: 0.1))
        b.setRGB(x: marker.x, y: marker.y, SIMD3(repeating: 1))
        let image = Renderer.shared.image(from: b)
        let crop = CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.8) // x 10..<30, y 2..<18
        for turns in 0..<4 {
            for flipH in [false, true] {
                for flipV in [false, true] {
                    var g = FrameGeometry(crop: crop)
                    g.quarterTurns = turns
                    g.flipH = flipH
                    g.flipV = flipV
                    let out = Renderer.shared.pixelBuffer(from: NegativeConverter.source(from: image, geometry: g))
                    var found: (Int, Int)?
                    for y in 0..<out.height { for x in 0..<out.width where out.rgb(x: x, y: y).x > 0.9 { found = (x, y) } }
                    guard let found else { return XCTFail("marker lost for \(g)") }
                    let p = CGPoint(x: (CGFloat(found.0) + 0.5) / CGFloat(out.width), y: (CGFloat(found.1) + 0.5) / CGFloat(out.height))
                    let s = NegativeConverter.sourcePoint(forOutput: p, geometry: g)
                    XCTAssertEqual(s.x * 40, CGFloat(marker.x) + 0.5, accuracy: 0.01, "\(g)")
                    XCTAssertEqual(s.y * 20, CGFloat(marker.y) + 0.5, accuracy: 0.01, "\(g)")
                }
            }
        }
    }

    func testSampleAveragesAroundThePoint() {
        var b = PixelBuffer(width: 60, height: 40, fill: SIMD3(0.1, 0.2, 0.3))
        b.fill(PixelBox(x0: 30, y0: 0, x1: 60, y1: 20), SIMD3(0.6, 0.5, 0.4)) // top-right quadrant
        let image = Renderer.shared.image(from: b)
        assertClose(Pipeline.sample(linear: image, sourceUnit: CGPoint(x: 0.75, y: 0.25)), SIMD3(0.6, 0.5, 0.4), 1e-3)
        assertClose(Pipeline.sample(linear: image, sourceUnit: CGPoint(x: 0.25, y: 0.75)), SIMD3(0.1, 0.2, 0.3), 1e-3)
        // At the very corner the patch is clipped to the image, not empty.
        assertClose(Pipeline.sample(linear: image, sourceUnit: CGPoint(x: 0, y: 1)), SIMD3(0.1, 0.2, 0.3), 1e-3)
    }

    func spec() -> FrameSpec {
        FrameSpec(geometry: FrameGeometry(crop: unit), filmType: .colorNegative, analysis: analysis, adjustments: Adjustments())
    }

    func testViewportRendersOnlyThatPart() throws {
        let image = Renderer.shared.image(from: PixelBuffer(width: 400, height: 200, fill: SIMD3(repeating: 0.1)))
        let part = try XCTUnwrap(Pipeline.renderCGImage(linear: image, spec: spec(),
                                                        viewport: CGRect(x: 0.5, y: 0.25, width: 0.25, height: 0.5)))
        XCTAssertEqual(part.width, 100)
        XCTAssertEqual(part.height, 100)
    }

    func testMaxPixelsScalesDownButNeverUp() throws {
        let image = Renderer.shared.image(from: PixelBuffer(width: 400, height: 200, fill: SIMD3(repeating: 0.1)))
        let small = try XCTUnwrap(Pipeline.renderCGImage(linear: image, spec: spec(), maxPixels: CGSize(width: 100, height: 100)))
        XCTAssertEqual(small.width, 100)
        XCTAssertEqual(small.height, 50)
        let same = try XCTUnwrap(Pipeline.renderCGImage(linear: image, spec: spec(), maxPixels: CGSize(width: 4000, height: 4000)))
        XCTAssertEqual(same.width, 400)
    }

    func testSourceRenderingIsNotInverted() throws {
        var b = PixelBuffer(width: 40, height: 20, fill: SIMD3(repeating: 0.02))
        b.fill(PixelBox(x0: 20, y0: 0, x1: 40, y1: 20), SIMD3(repeating: 0.8))
        let cg = try XCTUnwrap(Pipeline.renderSourceCGImage(linear: Renderer.shared.image(from: b), geometry: FrameGeometry(crop: unit)))
        let out = Renderer.shared.pixelBuffer(from: CIImage(cgImage: cg))
        XCTAssertGreaterThan(out.rgb(x: 30, y: 10).x, out.rgb(x: 10, y: 10).x + 0.3)
    }

    func testPixelSizeAndNativeSize() throws {
        let url = TestSupport.tempDir().appendingPathComponent("scan.tif")
        try TestSupport.writeTIFF(TestSupport.scan(), to: url)
        XCTAssertEqual(RawLoader.pixelSize(url: url), CGSize(width: 300, height: 200))
        XCTAssertNil(RawLoader.pixelSize(url: URL(fileURLWithPath: "/nonexistent.dng")))
        XCTAssertEqual(try Pipeline.analyze(url: url, format: .full, filmType: .colorNegative).nativeSize, CGSize(width: 300, height: 200))
    }

    func testSessionFrameRejectedRoundTripsAndOldFilesDecode() throws {
        let frame = SessionFrame(sourcePath: "/a.cr3", halfIndex: nil, geometry: FrameGeometry(crop: unit),
                                 adjustments: Adjustments(), rejected: true)
        let data = try JSONEncoder().encode(frame)
        XCTAssertEqual(try JSONDecoder().decode(SessionFrame.self, from: data).rejected, true)
        // A file written before `rejected` existed.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["rejected"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(try JSONDecoder().decode(SessionFrame.self, from: old).rejected)
    }
}
