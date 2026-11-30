import CoreImage
import XCTest
@testable import NegativeLabCore

final class PipelineTests: XCTestCase {
    let base = SIMD3<Float>(0.8, 0.5, 0.3)
    let gamma = SIMD3<Float>(0.9, 1.0, 1.1)
    let levels: [Float] = [0.2, 0.5, 0.8, 1.1]

    /// Orange-masked negative of four neutral gray bars, with a different contrast per channel.
    func barScan() -> PixelBuffer {
        TestSupport.scan(base: base, image: { [base, gamma, levels] x, _ in
            let bar = min(3, (x - 30) * 4 / 240)
            let l = levels[bar]
            return SIMD3(base.x * pow(10, -gamma.x * l), base.y * pow(10, -gamma.y * l), base.z * pow(10, -gamma.z * l))
        })
    }

    func writeScan(_ buffer: PixelBuffer, name: String = "scan.tif") throws -> URL {
        let url = TestSupport.tempDir().appendingPathComponent(name)
        try TestSupport.writeTIFF(buffer, to: url)
        return url
    }

    func testFullFrameScanConvertsToNeutralGrayBars() throws {
        let url = try writeScan(barScan())
        let analysis = try Pipeline.analyze(url: url, format: .full, filmType: .colorNegative)
        XCTAssertEqual(analysis.frames.count, 1)
        let frame = analysis.frames[0]
        XCTAssertNil(frame.halfIndex)
        XCTAssertFalse(frame.needsReview)
        XCTAssertEqual(frame.crop.minX, 0.1, accuracy: 0.012)
        XCTAssertEqual(frame.crop.maxY, 0.85, accuracy: 0.012)

        let resolved = Pipeline.resolveAll([frame.stats], rollConsistency: true)
        let spec = FrameSpec(geometry: FrameGeometry(crop: frame.crop), filmType: .colorNegative,
                             analysis: resolved[0], adjustments: Adjustments())
        let out = TestSupport.tempDir().appendingPathComponent("out.tif")
        try Pipeline.export(url: url, spec: spec, to: out, options: ExportOptions(format: .tiff16))

        let result = Renderer.shared.pixelBuffer(from: try RawLoader.load(url: out))
        XCTAssertEqual(result.width, 238, accuracy: 4)
        var previous: Float = -1
        var values: [Float] = []
        for bar in 0..<4 {
            let p = result.rgb(x: result.width * (2 * bar + 1) / 8, y: result.height / 2)
            XCTAssertEqual(p.x, p.y, accuracy: 0.02, "bar \(bar) is neutral")
            XCTAssertEqual(p.y, p.z, accuracy: 0.02, "bar \(bar) is neutral")
            XCTAssertGreaterThan(p.y, previous)
            previous = p.y
            values.append(p.y)
        }
        XCTAssertLessThan(values[0], 0.02)
        XCTAssertGreaterThan(values[3], 0.95)
    }

    func testHalfFrameScanYieldsTwoFrames() throws {
        // Picture area x 30..<270; unexposed gap at x 146..<154.
        let scan = TestSupport.scan(image: { x, y in
            (146..<154).contains(x) ? SIMD3(repeating: 0.8) : SIMD3(repeating: TestSupport.pattern(x, y))
        })
        let analysis = try Pipeline.analyze(url: try writeScan(scan), format: .half, filmType: .colorNegative)
        XCTAssertEqual(analysis.frames.map(\.halfIndex), [0, 1])
        XCTAssertEqual(analysis.split?.confident, true)
        XCTAssertFalse(analysis.frames[0].needsReview)
        XCTAssertEqual(analysis.frames[0].crop.maxX, 146.0 / 300.0, accuracy: 0.012)
        XCTAssertEqual(analysis.frames[1].crop.minX, 154.0 / 300.0, accuracy: 0.012)
    }

    func testHalfFrameWithoutGapIsFlaggedForReview() throws {
        let analysis = try Pipeline.analyze(url: try writeScan(TestSupport.scan()), format: .half, filmType: .colorNegative)
        XCTAssertEqual(analysis.frames.count, 2)
        XCTAssertTrue(analysis.frames[0].needsReview)
        XCTAssertEqual(analysis.frames[0].crop.maxX, 0.5, accuracy: 0.01)
    }

    func testRollConsistencyToggleChangesResolution() {
        let a = FrameStats(low: SIMD3(0.2, 0.4, 0.6), high: SIMD3(1.2, 1.4, 1.6))
        let b = FrameStats(low: SIMD3(0.5, 0.4, 0.6), high: SIMD3(1.5, 1.4, 1.6))
        let independent = Pipeline.resolveAll([a, a, b], rollConsistency: false)
        let roll = Pipeline.resolveAll([a, a, b], rollConsistency: true)
        assertClose(independent[2].dLow, b.low, 1e-6)
        XCTAssertNotEqual(roll[2].dLow, b.low)
        XCTAssertEqual(roll.count, 3)
    }

    func testRenderCGImageProducesEightBitPreview() throws {
        let url = try writeScan(barScan())
        let analysis = try Pipeline.analyze(url: url, format: .full, filmType: .colorNegative)
        let spec = FrameSpec(geometry: FrameGeometry(crop: analysis.frames[0].crop), filmType: .colorNegative,
                             analysis: Pipeline.resolveAll([analysis.frames[0].stats], rollConsistency: false)[0],
                             adjustments: Adjustments())
        let cg = try XCTUnwrap(Pipeline.renderCGImage(linear: analysis.proxy, spec: spec))
        XCTAssertEqual(cg.bitsPerComponent, 8)
        XCTAssertEqual(cg.width, 238, accuracy: 4)
    }

    func testAnalyzeMissingFileThrows() {
        XCTAssertThrowsError(try Pipeline.analyze(url: URL(fileURLWithPath: "/nonexistent/a.dng"), format: .full, filmType: .colorNegative))
    }
}
