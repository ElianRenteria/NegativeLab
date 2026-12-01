import CoreGraphics
import CoreImage
import Foundation
import ImageIO

public enum RawLoader {
    public enum LoadError: LocalizedError {
        case unreadable(URL)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let url):
                return "Could not read \(url.lastPathComponent). The file may be damaged or from an unsupported camera."
            }
        }
    }

    public static let rawExtensions: Set<String> = [
        "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf",
        "rw2", "pef", "srw", "3fr", "fff", "iiq", "erf", "mrw", "mos", "x3f", "gpr",
    ]
    public static let bitmapExtensions: Set<String> = ["tif", "tiff", "jpg", "jpeg", "png"]

    public static func isSupported(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return rawExtensions.contains(ext) || bitmapExtensions.contains(ext)
    }

    /// Loads a scan as a linear image with its extent origin at (0, 0).
    /// - Parameter maxLongEdge: when set, the image is decoded no larger than this (never upscaled).
    public static func load(url: URL, maxLongEdge: Int? = nil) throws -> CIImage {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw LoadError.unreadable(url) }
        if rawExtensions.contains(url.pathExtension.lowercased()), let raw = CIRAWFilter(imageURL: url) {
            // Scene-linear, unprocessed: no tone curve, sharpening, noise reduction or gamut mapping,
            // and a fixed white balance so every frame of a roll decodes identically.
            raw.boostAmount = 0
            raw.isGamutMappingEnabled = false
            raw.sharpnessAmount = 0
            raw.luminanceNoiseReductionAmount = 0
            raw.colorNoiseReductionAmount = 0
            raw.moireReductionAmount = 0
            raw.contrastAmount = 0
            raw.localToneMapAmount = 0
            raw.neutralTemperature = 5500
            raw.neutralTint = 0
            raw.exposure = 0
            if let maxLongEdge {
                let long = max(raw.nativeSize.width, raw.nativeSize.height)
                if long > 0 { raw.scaleFactor = min(1, Float(CGFloat(maxLongEdge) / long)) }
            }
            if let out = raw.outputImage, !out.extent.isInfinite, !out.extent.isEmpty {
                return atOrigin(out)
            }
        }
        guard var image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
              !image.extent.isInfinite, !image.extent.isEmpty
        else { throw LoadError.unreadable(url) }
        if let maxLongEdge {
            let long = max(image.extent.width, image.extent.height)
            let s = min(1, CGFloat(maxLongEdge) / long)
            if s < 1 { image = image.transformed(by: CGAffineTransform(scaleX: s, y: s)) }
        }
        return atOrigin(image)
    }

    /// Full pixel size of a scan as displayed (orientation applied), without decoding it.
    public static func pixelSize(url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0
        else { return nil }
        let orientation = p[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func atOrigin(_ image: CIImage) -> CIImage {
        let e = image.extent
        return image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    }
}
