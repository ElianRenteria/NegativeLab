import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import NegativeLabCore

func assertClose(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tol: Float, file: StaticString = #filePath, line: UInt = #line) {
    for c in 0..<3 {
        XCTAssertEqual(a[c], b[c], accuracy: tol, "channel \(c)", file: file, line: line)
    }
}

enum TestSupport {
    /// Deterministic mid-density texture, 0.1...0.5 transmittance.
    static func pattern(_ x: Int, _ y: Int) -> Float {
        0.1 + 0.4 * Float((x * 7 + y * 13) % 17) / 17
    }

    /// Synthetic camera scan: dark holder border, bright film-base rebate ring, image area.
    static func scan(
        width: Int = 300, height: Int = 200, holder: Int = 20, rebate: Int = 10,
        base: SIMD3<Float> = SIMD3(repeating: 0.8),
        image: (Int, Int) -> SIMD3<Float> = { x, y in SIMD3(repeating: TestSupport.pattern(x, y)) }
    ) -> PixelBuffer {
        var b = PixelBuffer(width: width, height: height, fill: SIMD3(repeating: 0.005))
        b.fill(PixelBox(x0: holder, y0: holder, x1: width - holder, y1: height - holder), base)
        let m = holder + rebate
        for y in m..<(height - m) {
            for x in m..<(width - m) { b.setRGB(x: x, y: y, image(x, y)) }
        }
        return b
    }

    static func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NegativeLabTests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes a buffer as a 16-bit linear Rec. 2020 TIFF (stands in for a scan file).
    static func writeTIFF(_ buffer: PixelBuffer, to url: URL) throws {
        let space = CGColorSpace(name: CGColorSpace.linearITUR_2020)!
        let image = Renderer.shared.image(from: buffer)
        guard let cg = Renderer.shared.cgImage(image, format: .RGBA16, colorSpace: space),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}
