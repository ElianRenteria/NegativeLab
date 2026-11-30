import CoreGraphics
import Foundation

public struct FrameDetection: Equatable, Sendable {
    /// Picture area as a unit rectangle, top-left origin.
    public var frame: CGRect
    /// False when detection fell back to a default.
    public var confident: Bool
    /// Color of unexposed film (linear transmittance) measured from the rebate, when visible.
    public var base: SIMD3<Float>?

    public init(frame: CGRect, confident: Bool, base: SIMD3<Float>? = nil) {
        self.frame = frame
        self.confident = confident
        self.base = base
    }
}

public struct HalfSplit: Equatable, Sendable {
    /// Center of the gap between the two half frames, in unit coordinates of the whole
    /// source image along the split axis.
    public var position: CGFloat
    /// Width of the gap in the same units.
    public var gap: CGFloat
    public var confident: Bool
    /// True when the halves sit side by side (split along x).
    public var horizontal: Bool

    public init(position: CGFloat, gap: CGFloat, confident: Bool, horizontal: Bool) {
        self.position = position
        self.gap = gap
        self.confident = confident
        self.horizontal = horizontal
    }
}

public enum FrameDetector {
    /// A line is holder when its bright (90th percentile) pixels are below this fraction of the
    /// scan's bright level. Kept low (density 1.5 below the brightest film) so dense picture
    /// areas at the frame edge are not mistaken for holder.
    static let holderThreshold: Float = 0.03
    /// A line is unexposed film when its median is at least this fraction of film base.
    static let rebateThreshold: Float = 0.85
    /// Rebate is never wider than this fraction of the dimension.
    static let maxRebate = 0.10
    static let edgeInset: CGFloat = 0.005
    static let minArea: CGFloat = 0.30
    /// A gap wider than this fraction of the frame is picture content, not a gap.
    static let maxGap = 0.10
    public static let fallbackFrame = CGRect(x: 0.02, y: 0.02, width: 0.96, height: 0.96)

    /// - Parameter positive: slide film; its unexposed border is black like the holder, so
    ///   there is no bright rebate to trim or measure.
    public static func detectFrame(in b: PixelBuffer, positive: Bool = false) -> FrameDetection {
        let fallback = FrameDetection(frame: fallbackFrame, confident: false)
        guard b.width >= 16, b.height >= 16 else { return fallback }
        let ref = percentile(b, b.full, 0.99)
        guard ref > 0 else { return fallback }

        // 1. Trim the dark holder.
        let darkLimit = holderThreshold * ref
        let (cx0, cx1) = trimDark(profile(b, b.full, columns: true, q: 0.9), below: darkLimit)
        let (ry0, ry1) = trimDark(profile(b, b.full, columns: false, q: 0.9), below: darkLimit)
        var box = PixelBox(x0: cx0, y0: ry0, x1: cx1, y1: ry1)
        guard box.width >= 8, box.height >= 8 else { return fallback }

        if positive {
            let rect = b.unitRect(for: box)
            guard rect.width * rect.height >= minArea else { return fallback }
            return FrameDetection(frame: rect.insetBy(dx: rect.width * edgeInset, dy: rect.height * edgeInset), confident: true)
        }

        // 2. Trim the bright rebate.
        let brightLimit = rebateThreshold * percentile(b, box, 0.99)
        let (left, right) = trimBright(profile(b, box, columns: true, q: 0.5), atLeast: brightLimit)
        let (top, bottom) = trimBright(profile(b, box, columns: false, q: 0.5), atLeast: brightLimit)
        let outer = box
        box = PixelBox(x0: box.x0 + left, y0: box.y0 + top, x1: box.x1 - right, y1: box.y1 - bottom)

        let rect = b.unitRect(for: box)
        guard rect.width * rect.height >= minArea else { return fallback }
        return FrameDetection(
            frame: rect.insetBy(dx: rect.width * edgeInset, dy: rect.height * edgeInset),
            confident: true,
            base: medianRGB(b, in: outer, excluding: box)
        )
    }

    /// Per-channel median of the pixels in `outer` that are not in `inner`; nil when there are too few.
    public static func medianRGB(_ b: PixelBuffer, in outer: PixelBox, excluding inner: PixelBox?) -> SIMD3<Float>? {
        var channels = [[Float]](repeating: [], count: 3)
        for y in outer.y0..<outer.y1 {
            for x in outer.x0..<outer.x1 {
                if let inner, x >= inner.x0, x < inner.x1, y >= inner.y0, y < inner.y1 { continue }
                let v = b.rgb(x: x, y: y)
                channels[0].append(v.x)
                channels[1].append(v.y)
                channels[2].append(v.z)
            }
        }
        guard channels[0].count >= 50 else { return nil }
        var out = SIMD3<Float>()
        for c in 0..<3 {
            channels[c].sort()
            out[c] = channels[c][channels[c].count / 2]
        }
        return out
    }

    /// Pixel box of the gap between two half frames.
    public static func gapBox(in b: PixelBuffer, frame: CGRect, split: HalfSplit) -> PixelBox {
        let half = split.gap / 2
        let rect = split.horizontal
            ? CGRect(x: split.position - half, y: frame.minY, width: split.gap, height: frame.height)
            : CGRect(x: frame.minX, y: split.position - half, width: frame.width, height: split.gap)
        return b.box(forUnit: rect)
    }

    /// - Parameter positive: slide film, where the gap between frames is dark instead of bright.
    public static func splitHalfFrame(in b: PixelBuffer, frame: CGRect, positive: Bool = false) -> HalfSplit {
        let box = b.box(forUnit: frame)
        let horizontal = box.width >= box.height
        let center = horizontal ? frame.midX : frame.midY
        let fallback = HalfSplit(position: center, gap: 0, confident: false, horizontal: horizontal)

        let raw = profile(b, box, columns: horizontal, q: 0.5)
        let n = raw.count
        guard n >= 20 else { return fallback }
        let base = percentile(b, box, 0.99)
        guard base > 0 else { return fallback }
        // "Gap-ness": brightness for negatives, darkness for slides.
        let smooth = boxBlur(raw, radius: max(1, n / 200)).map { positive ? base - $0 : $0 }
        let lo = Int(Double(n) * 0.35)
        let hi = Int(Double(n) * 0.65)
        guard let peakIndex = (lo..<hi).max(by: { smooth[$0] < smooth[$1] }) else { return fallback }
        let peak = smooth[peakIndex]
        guard peak >= rebateThreshold * base else { return fallback }

        var a = peakIndex
        var c = peakIndex
        while a > lo, smooth[a - 1] >= 0.9 * peak { a -= 1 }
        while c < hi - 1, smooth[c + 1] >= 0.9 * peak { c += 1 }
        let gapPixels = c - a + 1
        guard Double(gapPixels) <= Double(n) * maxGap else { return fallback }

        let origin = horizontal ? box.x0 : box.y0
        let dimension = CGFloat(horizontal ? b.width : b.height)
        return HalfSplit(
            position: (CGFloat(origin) + CGFloat(a + c + 1) / 2) / dimension,
            gap: CGFloat(gapPixels) / dimension,
            confident: true,
            horizontal: horizontal
        )
    }

    /// The two half-frame rectangles, left (or top) first, with the gap removed.
    public static func halfRects(frame: CGRect, split: HalfSplit) -> [CGRect] {
        let half = split.gap / 2
        if split.horizontal {
            let cutA = min(max(split.position - half, frame.minX), frame.maxX)
            let cutB = min(max(split.position + half, frame.minX), frame.maxX)
            return [
                CGRect(x: frame.minX, y: frame.minY, width: cutA - frame.minX, height: frame.height),
                CGRect(x: cutB, y: frame.minY, width: frame.maxX - cutB, height: frame.height),
            ]
        }
        let cutA = min(max(split.position - half, frame.minY), frame.maxY)
        let cutB = min(max(split.position + half, frame.minY), frame.maxY)
        return [
            CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: cutA - frame.minY),
            CGRect(x: frame.minX, y: cutB, width: frame.width, height: frame.maxY - cutB),
        ]
    }

    // MARK: - Helpers

    /// Per-column (or per-row) quantile of luminance inside `box`.
    static func profile(_ b: PixelBuffer, _ box: PixelBox, columns: Bool, q: Double) -> [Float] {
        let n = columns ? box.width : box.height
        let m = columns ? box.height : box.width
        guard n > 0, m > 0 else { return [] }
        var out = [Float](repeating: 0, count: n)
        var line = [Float](repeating: 0, count: m)
        let pickIndex = min(m - 1, Int((Double(m - 1) * q).rounded()))
        for i in 0..<n {
            for j in 0..<m {
                line[j] = columns
                    ? b.luminance(x: box.x0 + i, y: box.y0 + j)
                    : b.luminance(x: box.x0 + j, y: box.y0 + i)
            }
            line.sort()
            out[i] = line[pickIndex]
        }
        return out
    }

    static func percentile(_ b: PixelBuffer, _ box: PixelBox, _ q: Double) -> Float {
        var values = [Float]()
        values.reserveCapacity(box.width * box.height)
        for y in box.y0..<box.y1 {
            for x in box.x0..<box.x1 { values.append(b.luminance(x: x, y: y)) }
        }
        guard !values.isEmpty else { return 0 }
        values.sort()
        return values[min(values.count - 1, Int((Double(values.count - 1) * q).rounded()))]
    }

    /// Index range left after removing leading/trailing entries below `limit`.
    static func trimDark(_ p: [Float], below limit: Float) -> (Int, Int) {
        var lo = 0
        var hi = p.count
        while lo < hi - 1, p[lo] < limit { lo += 1 }
        while hi - 1 > lo, p[hi - 1] < limit { hi -= 1 }
        return (lo, hi)
    }

    /// Width of the bright band at the start and at the end of a profile. A band may begin
    /// after a few blurred transition entries (the holder's soft edge). A band that does not
    /// end within `maxRebate` of the length is picture content and counts as zero.
    static func trimBright(_ p: [Float], atLeast limit: Float) -> (Int, Int) {
        let cap = Int(Double(p.count) * maxRebate)
        let slack = max(2, p.count / 200)
        func band(_ at: (Int) -> Float) -> Int {
            var i = 0
            while i < slack, i < cap, at(i) < limit { i += 1 }
            guard i < cap, at(i) >= limit else { return 0 }
            while i < cap, at(i) >= limit { i += 1 }
            return i >= cap ? 0 : i
        }
        return (band { p[$0] }, band { p[p.count - 1 - $0] })
    }

    static func boxBlur(_ p: [Float], radius: Int) -> [Float] {
        var out = [Float](repeating: 0, count: p.count)
        for i in 0..<p.count {
            let a = max(0, i - radius)
            let c = min(p.count - 1, i + radius)
            var sum: Float = 0
            for j in a...c { sum += p[j] }
            out[i] = sum / Float(c - a + 1)
        }
        return out
    }
}
