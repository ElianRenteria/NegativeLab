import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ExportFormat: String, CaseIterable, Sendable {
    case tiff16, jpeg

    public var fileExtension: String { self == .tiff16 ? "tif" : "jpg" }
    public var label: String { self == .tiff16 ? "16-bit TIFF (Adobe RGB)" : "JPEG (sRGB)" }
}

public struct ExportOptions: Sendable {
    public var format: ExportFormat
    public var jpegQuality: Double

    public init(format: ExportFormat, jpegQuality: Double = 0.95) {
        self.format = format
        self.jpegQuality = jpegQuality
    }
}

public enum Exporter {
    public enum ExportError: LocalizedError {
        case renderFailed
        case writeFailed(URL)

        public var errorDescription: String? {
            switch self {
            case .renderFailed: return "The image could not be rendered."
            case .writeFailed(let url): return "Could not write \(url.lastPathComponent). Check free disk space and folder permissions."
            }
        }
    }

    /// File name (no extension) for an output frame: source name, plus `_a` / `_b` for half frames.
    public static func outputName(source: URL, halfIndex: Int?) -> String {
        let stem = source.deletingPathExtension().lastPathComponent
        guard let halfIndex else { return stem }
        return stem + (halfIndex == 0 ? "_a" : "_b")
    }

    /// A URL in `directory` that neither exists on disk nor is in `reserved`.
    public static func uniqueURL(directory: URL, baseName: String, ext: String, reserved: Set<URL>) -> URL {
        var candidate = directory.appendingPathComponent(baseName).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) || reserved.contains(candidate) {
            candidate = directory.appendingPathComponent("\(baseName)-\(n)").appendingPathExtension(ext)
            n += 1
        }
        return candidate
    }

    /// Capture metadata worth carrying from the scan into the export.
    public static func sourceMetadata(_ url: URL) -> [CFString: Any] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else { return [:] }
        var out: [CFString: Any] = [:]
        if var exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = nil
            exif[kCGImagePropertyExifPixelYDimension] = nil
            out[kCGImagePropertyExifDictionary] = exif
        }
        if let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            var keep: [CFString: Any] = [:]
            for key in [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime,
                        kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright] {
                keep[key] = tiff[key]
            }
            out[kCGImagePropertyTIFFDictionary] = keep
        }
        if let gps = p[kCGImagePropertyGPSDictionary] { out[kCGImagePropertyGPSDictionary] = gps }
        return out
    }

    public static func write(_ image: CIImage, to url: URL, options: ExportOptions, metadata: [CFString: Any]) throws {
        let isTIFF = options.format == .tiff16
        guard let rendered = Renderer.shared.cgImage(
            image,
            format: isTIFF ? .RGBA16 : .RGBA8,
            colorSpace: isTIFF ? Renderer.adobeRGB : Renderer.sRGB
        ) else { throw ExportError.renderFailed }

        var props = metadata
        var tiff = (metadata[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
        tiff[kCGImagePropertyTIFFSoftware] = "NegativeLab"
        if isTIFF { tiff[kCGImagePropertyTIFFCompression] = 5 } // LZW
        props[kCGImagePropertyTIFFDictionary] = tiff
        props[kCGImagePropertyOrientation] = 1
        if !isTIFF { props[kCGImageDestinationLossyCompressionQuality] = options.jpegQuality }

        let type = (isTIFF ? UTType.tiff : UTType.jpeg).identifier as CFString
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            throw ExportError.writeFailed(url)
        }
        CGImageDestinationAddImage(dest, opaque(rendered), props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ExportError.writeFailed(url) }
    }

    /// Same pixels, with the alpha channel marked as unused so it is not written.
    static func opaque(_ cg: CGImage) -> CGImage {
        guard let provider = cg.dataProvider, let space = cg.colorSpace else { return cg }
        var info = cg.bitmapInfo
        info.remove(.alphaInfoMask)
        info.insert(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue))
        return CGImage(
            width: cg.width, height: cg.height,
            bitsPerComponent: cg.bitsPerComponent, bitsPerPixel: cg.bitsPerPixel, bytesPerRow: cg.bytesPerRow,
            space: space, bitmapInfo: info, provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ) ?? cg
    }
}
