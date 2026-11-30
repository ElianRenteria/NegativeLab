import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Image-based dust and scratch removal for positives.
///
/// Camera scans have no infrared channel, so dust is found by shape: a morphological
/// opening (closing for dark dust) erases features narrower than about twice the radius,
/// and pixels that differ strongly from that result are replaced by it. Small real
/// details that look the same (stars, catchlights) can be removed too, which is why this
/// is off by default.
public enum DustRemover {
    public struct Params: Equatable, Sendable {
        /// Morphology radius in pixels.
        public var radius: CGFloat
        /// Minimum brightness difference, display-gamma units 0...1.
        public var threshold: Float
    }

    /// Detection settings for a strength, scaled to the image size.
    public static func params(_ strength: DustStrength, longEdge: CGFloat) -> Params? {
        switch strength {
        case .off: return nil
        case .low: return Params(radius: max(1.5, longEdge * 0.0007), threshold: 0.30)
        case .medium: return Params(radius: max(2, longEdge * 0.0012), threshold: 0.20)
        case .high: return Params(radius: max(2.5, longEdge * 0.0018), threshold: 0.12)
        }
    }

    /// The image with features narrower than about `2 * radius` erased.
    static func background(_ image: CIImage, radius: CGFloat, darkDust: Bool) -> CIImage {
        let erode = CIFilter.morphologyMinimum()
        let dilate = CIFilter.morphologyMaximum()
        erode.radius = Float(radius)
        dilate.radius = Float(radius)
        let source = image.clampedToExtent()
        if darkDust {
            dilate.inputImage = source
            erode.inputImage = dilate.outputImage
            return (erode.outputImage ?? image).cropped(to: image.extent)
        }
        erode.inputImage = source
        dilate.inputImage = erode.outputImage
        return (dilate.outputImage ?? image).cropped(to: image.extent)
    }

    static func displayEncoded(_ image: CIImage) -> CIImage {
        let gamma = CIFilter.gammaAdjust()
        gamma.inputImage = image
        gamma.power = 1 / ToneMapper.displayGamma
        return gamma.outputImage ?? image
    }

    /// Soft grayscale mask (1 = replace) of detected dust.
    static func mask(_ image: CIImage, background: CIImage, params: Params) -> CIImage {
        let difference = CIFilter.differenceBlendMode()
        difference.inputImage = displayEncoded(image)
        difference.backgroundImage = displayEncoded(background)

        // mean(rgb) difference, ramped from 0 at the threshold to 1 shortly above it.
        let gain: CGFloat = 12
        let weights = CIVector(x: gain / 3, y: gain / 3, z: gain / 3, w: 0)
        let ramp = CIFilter.colorMatrix()
        ramp.inputImage = difference.outputImage
        ramp.rVector = weights
        ramp.gVector = weights
        ramp.bVector = weights
        ramp.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        let bias = -CGFloat(params.threshold) * gain
        ramp.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)

        let clamp = CIFilter.colorClamp()
        clamp.inputImage = ramp.outputImage
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 1)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)

        // Grow the mask over the soft edge of each speck, then feather it.
        let grow = CIFilter.morphologyMaximum()
        grow.inputImage = clamp.outputImage?.clampedToExtent()
        grow.radius = Float(max(1, params.radius * 0.5))
        let feather = CIFilter.gaussianBlur()
        feather.inputImage = grow.outputImage
        feather.radius = Float(max(0.7, params.radius * 0.25))
        return (feather.outputImage ?? image).cropped(to: image.extent)
    }

    static func blend(_ top: CIImage, over bottom: CIImage, mask: CIImage) -> CIImage {
        let blend = CIFilter.blendWithMask()
        blend.inputImage = top
        blend.backgroundImage = bottom
        blend.maskImage = mask
        return (blend.outputImage ?? bottom).cropped(to: bottom.extent)
    }

    /// Removes dust using explicit detection settings.
    public static func apply(to image: CIImage, params: Params, darkDust: Bool) -> CIImage {
        let fill = background(image, radius: params.radius, darkDust: darkDust)
        return blend(fill, over: image, mask: mask(image, background: fill, params: params))
    }

    /// Removes dust at a strength scaled to the image size. `.off` returns the image unchanged.
    public static func apply(to image: CIImage, strength: DustStrength, darkDust: Bool) -> CIImage {
        guard let p = params(strength, longEdge: max(image.extent.width, image.extent.height)) else { return image }
        return apply(to: image, params: p, darkDust: darkDust)
    }

    /// The image with detected dust tinted red, for checking what would be removed.
    public static func overlay(on image: CIImage, strength: DustStrength, darkDust: Bool) -> CIImage {
        guard let p = params(strength, longEdge: max(image.extent.width, image.extent.height)) else { return image }
        let fill = background(image, radius: p.radius, darkDust: darkDust)
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: image.extent)
        return blend(red, over: image, mask: mask(image, background: fill, params: p))
    }
}
