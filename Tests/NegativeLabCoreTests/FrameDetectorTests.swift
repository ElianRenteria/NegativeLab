import CoreGraphics
import XCTest
@testable import NegativeLabCore

final class FrameDetectorTests: XCTestCase {
    func testFindsImageInsideHolderAndRebate() {
        let d = FrameDetector.detectFrame(in: TestSupport.scan())
        XCTAssertTrue(d.confident)
        // Image area is x 30..<270 of 300, y 30..<170 of 200.
        XCTAssertEqual(d.frame.minX, 0.1, accuracy: 0.012)
        XCTAssertEqual(d.frame.maxX, 0.9, accuracy: 0.012)
        XCTAssertEqual(d.frame.minY, 0.15, accuracy: 0.012)
        XCTAssertEqual(d.frame.maxY, 0.85, accuracy: 0.012)
    }

    func testSoftHolderEdgeDoesNotHideTheRebate() throws {
        // A real scan's holder edge is blurred: one dim column/row between holder and rebate.
        var b = TestSupport.scan()
        b.fill(PixelBox(x0: 20, y0: 20, x1: 21, y1: 180), SIMD3(repeating: 0.05))
        b.fill(PixelBox(x0: 279, y0: 20, x1: 280, y1: 180), SIMD3(repeating: 0.05))
        b.fill(PixelBox(x0: 20, y0: 20, x1: 280, y1: 21), SIMD3(repeating: 0.05))
        b.fill(PixelBox(x0: 20, y0: 179, x1: 280, y1: 180), SIMD3(repeating: 0.05))
        let d = FrameDetector.detectFrame(in: b)
        XCTAssertEqual(d.frame.minX, 0.1, accuracy: 0.012)
        XCTAssertEqual(d.frame.maxX, 0.9, accuracy: 0.012)
        XCTAssertEqual(d.frame.minY, 0.15, accuracy: 0.012)
        XCTAssertEqual(d.frame.maxY, 0.85, accuracy: 0.012)
        assertClose(try XCTUnwrap(d.base), SIMD3(repeating: 0.8), 1e-5)
    }

    func testMeasuresFilmBaseFromRebate() throws {
        let d = FrameDetector.detectFrame(in: TestSupport.scan(base: SIMD3(0.8, 0.5, 0.3)))
        assertClose(try XCTUnwrap(d.base), SIMD3(0.8, 0.5, 0.3), 1e-5)
    }

    func testBrightPictureAreaIsNotMistakenForRebate() {
        // Left third of the picture is unexposed (as bright as film base).
        let b = TestSupport.scan(image: { x, y in
            x < 110 ? SIMD3(repeating: 0.8) : SIMD3(repeating: TestSupport.pattern(x, y))
        })
        let d = FrameDetector.detectFrame(in: b)
        // Left edge stays at the holder edge (20/300) instead of eating into the picture.
        XCTAssertEqual(d.frame.minX, 20.0 / 300.0, accuracy: 0.012)
        XCTAssertEqual(d.frame.maxX, 0.9, accuracy: 0.012)
    }

    func testDensePictureEdgeIsNotMistakenForHolder() {
        // No rebate; the left part of the picture is very dense (5% of the brightest area).
        let scan = TestSupport.scan(rebate: 0, image: { x, y in
            x < 80 ? SIMD3(repeating: 0.04) : SIMD3(repeating: TestSupport.pattern(x, y) + 0.3)
        })
        let d = FrameDetector.detectFrame(in: scan, positive: true)
        XCTAssertEqual(d.frame.minX, 20.0 / 300.0, accuracy: 0.012)
    }

    func testBlackBufferFallsBack() {
        let d = FrameDetector.detectFrame(in: PixelBuffer(width: 100, height: 60, fill: .zero))
        XCTAssertFalse(d.confident)
        XCTAssertEqual(d.frame, FrameDetector.fallbackFrame)
    }

    func testScanWithoutBordersKeepsWholeImage() {
        var b = PixelBuffer(width: 120, height: 80, fill: .zero)
        for y in 0..<80 { for x in 0..<120 { b.setRGB(x: x, y: y, SIMD3(repeating: TestSupport.pattern(x, y))) } }
        let d = FrameDetector.detectFrame(in: b)
        XCTAssertTrue(d.confident)
        XCTAssertGreaterThan(d.frame.width, 0.97)
        XCTAssertGreaterThan(d.frame.height, 0.97)
        XCTAssertNil(d.base)
    }

    /// 400x200 buffer, full-frame picture with a bright gap column band.
    func halfFrameBuffer(gapStart: Int?, gapWidth: Int = 8, portrait: Bool = false) -> PixelBuffer {
        let w = portrait ? 200 : 400
        let h = portrait ? 400 : 200
        var b = PixelBuffer(width: w, height: h, fill: .zero)
        for y in 0..<h {
            for x in 0..<w {
                let along = portrait ? y : x
                let inGap = gapStart.map { along >= $0 && along < $0 + gapWidth } ?? false
                b.setRGB(x: x, y: y, SIMD3(repeating: inGap ? 0.8 : TestSupport.pattern(x, y)))
            }
        }
        return b
    }

    let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    func testFindsCenteredGap() {
        let s = FrameDetector.splitHalfFrame(in: halfFrameBuffer(gapStart: 196), frame: whole)
        XCTAssertTrue(s.confident)
        XCTAssertTrue(s.horizontal)
        XCTAssertEqual(s.position, 0.5, accuracy: 0.006)
        XCTAssertEqual(s.gap, 0.02, accuracy: 0.01)
    }

    func testFindsOffCenterGap() {
        let s = FrameDetector.splitHalfFrame(in: halfFrameBuffer(gapStart: 216), frame: whole)
        XCTAssertTrue(s.confident)
        XCTAssertEqual(s.position, 0.55, accuracy: 0.006)
    }

    func testNoGapFallsBackToCenter() {
        let s = FrameDetector.splitHalfFrame(in: halfFrameBuffer(gapStart: nil), frame: whole)
        XCTAssertFalse(s.confident)
        XCTAssertEqual(s.position, 0.5, accuracy: 1e-6)
        XCTAssertEqual(s.gap, 0, accuracy: 1e-6)
    }

    func testPortraitScanSplitsVertically() {
        let s = FrameDetector.splitHalfFrame(in: halfFrameBuffer(gapStart: 196, portrait: true), frame: whole)
        XCTAssertTrue(s.confident)
        XCTAssertFalse(s.horizontal)
        XCTAssertEqual(s.position, 0.5, accuracy: 0.006)
    }

    func testHalfRectsExcludeTheGap() {
        let frame = CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.6)
        let split = HalfSplit(position: 0.5, gap: 0.02, confident: true, horizontal: true)
        let r = FrameDetector.halfRects(frame: frame, split: split)
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r[0].minX, 0.1, accuracy: 1e-9)
        XCTAssertEqual(r[0].maxX, 0.49, accuracy: 1e-9)
        XCTAssertEqual(r[1].minX, 0.51, accuracy: 1e-9)
        XCTAssertEqual(r[1].maxX, 0.9, accuracy: 1e-9)
        XCTAssertEqual(r[0].minY, 0.2, accuracy: 1e-9)
        XCTAssertEqual(r[1].height, 0.6, accuracy: 1e-9)
    }

    func testHalfRectsVertical() {
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        let split = HalfSplit(position: 0.4, gap: 0, confident: false, horizontal: false)
        let r = FrameDetector.halfRects(frame: frame, split: split)
        XCTAssertEqual(r[0].maxY, 0.4, accuracy: 1e-9)
        XCTAssertEqual(r[1].minY, 0.4, accuracy: 1e-9)
        XCTAssertEqual(r[1].width, 1, accuracy: 1e-9)
    }
}
