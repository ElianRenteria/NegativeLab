import CoreGraphics
import CoreImage
import Foundation

/// Shared Core Image context and conversions between CIImage, PixelBuffer and CGImage.
public final class Renderer: @unchecked Sendable {
    public static let shared = Renderer()

    /// Space the negative is inverted in; the positive is interpreted in the same space.
    public static let inversionSpace = CGColorSpace(name: CGColorSpace.linearITUR_2020)!
    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    public static let adobeRGB = CGColorSpace(name: CGColorSpace.adobeRGB1998)!

    public let workingSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    public let context: CIContext

    private init() {
        context = CIContext(options: [
            .workingColorSpace: workingSpace,
            .workingFormat: CIFormat.RGBAf,
            .cacheIntermediates: false,
        ])
    }

    /// Wraps a buffer as an image in the working space (row 0 = top).
    public func image(from buffer: PixelBuffer) -> CIImage {
        let data = buffer.data.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(
            bitmapData: data,
            bytesPerRow: buffer.width * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: buffer.width, height: buffer.height),
            format: .RGBAf,
            colorSpace: workingSpace
        )
    }

    /// Renders an image to linear float pixels in the working space (row 0 = top).
    public func pixelBuffer(from image: CIImage) -> PixelBuffer {
        let extent = image.extent.integral
        let w = max(1, Int(extent.width))
        let h = max(1, Int(extent.height))
        var data = [Float](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { raw in
            context.render(
                image,
                toBitmap: raw.baseAddress!,
                rowBytes: w * 4 * MemoryLayout<Float>.size,
                bounds: extent,
                format: .RGBAf,
                colorSpace: workingSpace
            )
        }
        return PixelBuffer(width: w, height: h, data: data)
    }

    /// Renders once into a half-float bitmap so later renders do not redo upstream work.
    public func rasterize(_ image: CIImage) -> CIImage? {
        cgImage(image, format: .RGBAh, colorSpace: workingSpace).map { CIImage(cgImage: $0) }
    }

    public func cgImage(_ image: CIImage, format: CIFormat, colorSpace: CGColorSpace) -> CGImage? {
        context.createCGImage(image, from: image.extent.integral, format: format, colorSpace: colorSpace)
    }
}
