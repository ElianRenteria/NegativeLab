import CoreImage
import XCTest
@testable import NegativeLabCore

final class RendererTests: XCTestCase {
    func testPixelBufferRoundTripKeepsValuesAndRowOrder() {
        var b = PixelBuffer(width: 8, height: 4, fill: SIMD3(0.1, 0.2, 0.3))
        b.fill(PixelBox(x0: 0, y0: 0, x1: 8, y1: 1), SIMD3(0.8, 0.5, 0.25)) // top row
        let back = Renderer.shared.pixelBuffer(from: Renderer.shared.image(from: b))
        XCTAssertEqual(back.width, 8)
        XCTAssertEqual(back.height, 4)
        assertClose(back.rgb(x: 3, y: 0), SIMD3(0.8, 0.5, 0.25), 1e-4)
        assertClose(back.rgb(x: 3, y: 3), SIMD3(0.1, 0.2, 0.3), 1e-4)
    }

    func testRasterizeKeepsLinearValues() throws {
        let b = PixelBuffer(width: 8, height: 4, fill: SIMD3(0.02, 0.4, 1.0))
        let raster = try XCTUnwrap(Renderer.shared.rasterize(Renderer.shared.image(from: b)))
        assertClose(Renderer.shared.pixelBuffer(from: raster).rgb(x: 2, y: 2), SIMD3(0.02, 0.4, 1.0), 2e-3)
    }

    func testLoadsTiffAtFullSizeAndAsProxy() throws {
        let url = TestSupport.tempDir().appendingPathComponent("scan.tif")
        try TestSupport.writeTIFF(TestSupport.scan(), to: url)
        XCTAssertTrue(RawLoader.isSupported(url))

        let full = try RawLoader.load(url: url)
        XCTAssertEqual(full.extent, CGRect(x: 0, y: 0, width: 300, height: 200))
        // Rebate pixel just inside the holder border.
        assertClose(Renderer.shared.pixelBuffer(from: full).rgb(x: 25, y: 25), SIMD3(repeating: 0.8), 2e-3)

        let proxy = try RawLoader.load(url: url, maxLongEdge: 150)
        XCTAssertEqual(proxy.extent.width, 150, accuracy: 1)
        XCTAssertEqual(proxy.extent.height, 100, accuracy: 1)
    }

    func testProxyNeverUpscales() throws {
        let url = TestSupport.tempDir().appendingPathComponent("scan.tif")
        try TestSupport.writeTIFF(TestSupport.scan(), to: url)
        XCTAssertEqual(try RawLoader.load(url: url, maxLongEdge: 5000).extent.width, 300)
    }

    func testUnsupportedAndMissingFiles() {
        XCTAssertFalse(RawLoader.isSupported(URL(fileURLWithPath: "/tmp/notes.txt")))
        XCTAssertTrue(RawLoader.isSupported(URL(fileURLWithPath: "/tmp/IMG_0001.CR3")))
        XCTAssertThrowsError(try RawLoader.load(url: URL(fileURLWithPath: "/nonexistent/x.dng")))
    }
}
