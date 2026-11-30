import CoreGraphics
import Foundation

/// Half-open pixel rectangle: x0..<x1, y0..<y1.
public struct PixelBox: Equatable, Sendable {
    public var x0: Int
    public var y0: Int
    public var x1: Int
    public var y1: Int

    public init(x0: Int, y0: Int, x1: Int, y1: Int) {
        self.x0 = x0; self.y0 = y0; self.x1 = x1; self.y1 = y1
    }

    public var width: Int { max(0, x1 - x0) }
    public var height: Int { max(0, y1 - y0) }
}

/// RGBA 32-bit float image in linear light. Row 0 is the top of the image.
public struct PixelBuffer: Sendable {
    public let width: Int
    public let height: Int
    public var data: [Float]

    public init(width: Int, height: Int, data: [Float]) {
        precondition(data.count == width * height * 4, "PixelBuffer data must be RGBA float")
        self.width = width
        self.height = height
        self.data = data
    }

    public init(width: Int, height: Int, fill: SIMD3<Float>) {
        var d = [Float](repeating: 1, count: width * height * 4)
        for i in 0..<(width * height) {
            d[i * 4] = fill.x
            d[i * 4 + 1] = fill.y
            d[i * 4 + 2] = fill.z
        }
        self.init(width: width, height: height, data: d)
    }

    public var full: PixelBox { PixelBox(x0: 0, y0: 0, x1: width, y1: height) }

    public func rgb(x: Int, y: Int) -> SIMD3<Float> {
        let i = (y * width + x) * 4
        return SIMD3(data[i], data[i + 1], data[i + 2])
    }

    public func luminance(x: Int, y: Int) -> Float {
        let i = (y * width + x) * 4
        return (data[i] + data[i + 1] + data[i + 2]) / 3
    }

    public mutating func setRGB(x: Int, y: Int, _ v: SIMD3<Float>) {
        let i = (y * width + x) * 4
        data[i] = v.x
        data[i + 1] = v.y
        data[i + 2] = v.z
    }

    public mutating func fill(_ box: PixelBox, _ v: SIMD3<Float>) {
        for y in box.y0..<box.y1 {
            for x in box.x0..<box.x1 { setRGB(x: x, y: y, v) }
        }
    }

    /// Pixel box covering a unit rectangle (top-left origin), clamped to the buffer.
    public func box(forUnit r: CGRect) -> PixelBox {
        func clamp(_ v: CGFloat, _ hi: Int) -> Int { min(hi, max(0, Int(v.rounded()))) }
        return PixelBox(
            x0: clamp(r.minX * CGFloat(width), width),
            y0: clamp(r.minY * CGFloat(height), height),
            x1: clamp(r.maxX * CGFloat(width), width),
            y1: clamp(r.maxY * CGFloat(height), height)
        )
    }

    /// Unit rectangle (top-left origin) for a pixel box.
    public func unitRect(for b: PixelBox) -> CGRect {
        CGRect(
            x: CGFloat(b.x0) / CGFloat(width),
            y: CGFloat(b.y0) / CGFloat(height),
            width: CGFloat(b.width) / CGFloat(width),
            height: CGFloat(b.height) / CGFloat(height)
        )
    }
}
