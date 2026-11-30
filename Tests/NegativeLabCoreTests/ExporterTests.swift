import CoreImage
import ImageIO
import XCTest
@testable import NegativeLabCore

final class ExporterTests: XCTestCase {
    func properties(_ url: URL) throws -> [CFString: Any] {
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
    }

    func testOutputNames() {
        let src = URL(fileURLWithPath: "/scans/IMG_0042.CR3")
        XCTAssertEqual(Exporter.outputName(source: src, halfIndex: nil), "IMG_0042")
        XCTAssertEqual(Exporter.outputName(source: src, halfIndex: 0), "IMG_0042_a")
        XCTAssertEqual(Exporter.outputName(source: src, halfIndex: 1), "IMG_0042_b")
    }

    func testUniqueURLNeverCollides() throws {
        let dir = TestSupport.tempDir()
        let first = Exporter.uniqueURL(directory: dir, baseName: "IMG", ext: "tif", reserved: [])
        XCTAssertEqual(first.lastPathComponent, "IMG.tif")
        try Data().write(to: first)
        let second = Exporter.uniqueURL(directory: dir, baseName: "IMG", ext: "tif", reserved: [])
        XCTAssertEqual(second.lastPathComponent, "IMG-2.tif")
        let third = Exporter.uniqueURL(directory: dir, baseName: "IMG", ext: "tif", reserved: [second])
        XCTAssertEqual(third.lastPathComponent, "IMG-3.tif")
    }

    func testWritesSixteenBitAdobeRGBTiff() throws {
        let url = TestSupport.tempDir().appendingPathComponent("out.tif")
        let image = Renderer.shared.image(from: PixelBuffer(width: 32, height: 16, fill: SIMD3(0.2, 0.4, 0.6)))
        let meta: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TestCam"]]
        try Exporter.write(image, to: url, options: ExportOptions(format: .tiff16), metadata: meta)
        let p = try properties(url)
        XCTAssertEqual(p[kCGImagePropertyDepth] as? Int, 16)
        XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 32)
        XCTAssertEqual(p[kCGImagePropertyPixelHeight] as? Int, 16)
        XCTAssertEqual(p[kCGImagePropertyProfileName] as? String, "Adobe RGB (1998)")
        XCTAssertNotEqual(p[kCGImagePropertyHasAlpha] as? Bool, true)
        let tiff = try XCTUnwrap(p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        XCTAssertEqual(tiff[kCGImagePropertyTIFFMake] as? String, "TestCam")
        XCTAssertEqual(tiff[kCGImagePropertyTIFFSoftware] as? String, "NegativeLab")
    }

    func testWritesSRGBJpeg() throws {
        let url = TestSupport.tempDir().appendingPathComponent("out.jpg")
        let image = Renderer.shared.image(from: PixelBuffer(width: 32, height: 16, fill: SIMD3(0.2, 0.4, 0.6)))
        try Exporter.write(image, to: url, options: ExportOptions(format: .jpeg, jpegQuality: 0.9), metadata: [:])
        let p = try properties(url)
        XCTAssertEqual(p[kCGImagePropertyDepth] as? Int, 8)
        XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 32)
        XCTAssertTrue((p[kCGImagePropertyProfileName] as? String ?? "").contains("sRGB"))
    }

    func testWriteToMissingFolderThrows() {
        let image = Renderer.shared.image(from: PixelBuffer(width: 8, height: 8, fill: .zero))
        let url = URL(fileURLWithPath: "/nonexistent-folder/out.tif")
        XCTAssertThrowsError(try Exporter.write(image, to: url, options: ExportOptions(format: .tiff16), metadata: [:]))
    }
}
