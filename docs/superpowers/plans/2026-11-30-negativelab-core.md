# NegativeLab Core App Implementation Plan (Plan 1 of 2)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A double-clickable macOS app that takes camera-scanned RAW negatives (color and B&W, full-frame or half-frame), converts them to positives automatically, lets the user fix misses, and exports 16-bit TIFF or JPEG.

**Architecture:** A Swift package with a pure-logic core library (`NegativeLabCore`) and a SwiftUI executable (`NegativeLab`). Detection and analysis run on small float pixel buffers in plain Swift (unit-testable). The whole negative→positive tone conversion is baked into a per-channel 1D lookup table applied on the GPU by Core Image's built-in `CIColorCurves`, so there are no custom shaders. A shell script wraps the release binary into `NegativeLab.app`.

**Tech Stack:** Swift 6.3 toolchain (language mode 5), SwiftUI, Core Image, ImageIO, XCTest, Swift Package Manager.

**Scope:** Spec build-order steps 1–2 (core conversion, frame detection, half-frame split, editor, roll consistency, export). Plan 2 covers slides, film stock presets, dust removal, sessions, and is written after this app is running and tuned against real sample scans.

## Global Constraints

- macOS 15+, Apple Silicon. No third-party dependencies.
- Working color space: extended linear Rec. 2020, 32-bit float. Inversion space: linear Rec. 2020.
- Originals are never modified. Exports never overwrite; a numeric suffix is appended.
- TIFF export: 16-bit, Adobe RGB (1998), LZW. JPEG export: 8-bit, sRGB, quality default 0.95.
- Half-frame outputs are named `<source>_a` / `<source>_b`, ordered left→right (top→bottom for portrait scans).
- Pixel buffers are RGBA `Float`, row 0 = top. Unit rectangles (`0…1`) use a top-left origin.
- "Apply to all" copies tone/color adjustments only, never crop or split.
- Run all commands from `/Users/elianrenteria/Projects/NegativeLab`. Tests: `swift test`.

## Verified platform facts (probed on this machine, macOS 26.2 / Xcode 26.6)

- `CIFilter.colorCurves()` applies a per-channel 1D LUT (`curvesData` = RGB float triplets, `curvesDomain`, `colorSpace`); 4096 entries reproduces a log curve on linear input within 6e-4; input outside the domain is clamped.
- `CIContext.render(_:toBitmap:…)` writes row 0 = top of the image.
- `createCGImage(format: .RGBAh)` → `CIImage(cgImage:)` round-trips linear float values.
- `createCGImage(format: .RGBA16, colorSpace: adobeRGB)` + `CGImageDestination` writes a 16-bit TIFF with the profile embedded; the image carries an alpha channel unless stripped.
- `CIRAWFilter` exposes `boostAmount`, `sharpnessAmount`, `luminanceNoiseReductionAmount`, `colorNoiseReductionAmount`, `moireReductionAmount`, `contrastAmount`, `localToneMapAmount`, `isGamutMappingEnabled`, `neutralTemperature`, `neutralTint`, `exposure`, `scaleFactor`, `nativeSize`.

## File Structure

```
Package.swift
Sources/NegativeLabCore/
  Models.swift            FilmType, FrameFormat, Adjustments, FrameGeometry, FrameSpec
  PixelBuffer.swift       RGBA float buffer + PixelBox
  FilmAnalyzer.swift      density percentiles, roll balance, resolved analysis
  ToneMapper.swift        transmittance → linear positive, LUT builder
  FrameDetector.swift     film frame rectangle, half-frame split
  Renderer.swift          shared CIContext, CIImage ⇄ PixelBuffer / CGImage
  RawLoader.swift         file → linear CIImage
  NegativeConverter.swift crop, B&W collapse, LUT, orientation
  Exporter.swift          naming, metadata, TIFF/JPEG writing
  Pipeline.swift          analyze / resolve / render / export orchestration
Sources/NegativeLab/
  NegativeLabApp.swift    @main
  AppModel.swift          observable state + actions
  ContentView.swift       toolbar, drop zone, grid
  EditorView.swift        large preview + inspector
  ExportSheet.swift       export options
Tests/NegativeLabCoreTests/
  TestSupport.swift, FilmAnalyzerTests.swift, ToneMapperTests.swift,
  FrameDetectorTests.swift, RendererTests.swift, NegativeConverterTests.swift,
  ExporterTests.swift, PipelineTests.swift
scripts/build-app.sh, scripts/Info.plist
```

---

### Task 1: Package scaffold, models, pixel buffer

**Files:**
- Create: `Package.swift`, `Sources/NegativeLabCore/Models.swift`, `Sources/NegativeLabCore/PixelBuffer.swift`, `Tests/NegativeLabCoreTests/TestSupport.swift`

**Interfaces:**
- Produces: `FilmType`, `FrameFormat`, `Adjustments`, `FrameGeometry`, `FilmAnalysis`, `FrameSpec`, `PixelBuffer`, `PixelBox`, `TestSupport.scan(...)`, `TestSupport.pattern`, `assertClose`.

- [ ] **Step 1: Write the package manifest**

**File:** `Package.swift`
```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NegativeLab",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NegativeLabCore", targets: ["NegativeLabCore"]),
        .executable(name: "NegativeLab", targets: ["NegativeLab"]),
    ],
    targets: [
        .target(name: "NegativeLabCore"),
        .executableTarget(name: "NegativeLab", dependencies: ["NegativeLabCore"]),
        .testTarget(name: "NegativeLabCoreTests", dependencies: ["NegativeLabCore"]),
    ],
    swiftLanguageModes: [.v5]
)
```

- [ ] **Step 2: Write models**

**File:** `Sources/NegativeLabCore/Models.swift`
```swift
import CoreGraphics
import Foundation

public enum FilmType: String, CaseIterable, Codable, Sendable {
    case colorNegative, bwNegative

    public var label: String {
        switch self {
        case .colorNegative: return "Color negative"
        case .bwNegative: return "B&W negative"
        }
    }
}

public enum FrameFormat: String, CaseIterable, Codable, Sendable {
    case full, half

    public var label: String { self == .full ? "Full frame" : "Half frame" }
}

/// User corrections applied on top of the automatic conversion.
public struct Adjustments: Equatable, Codable, Sendable {
    /// Stops, -2...2.
    public var exposure: Float = 0
    /// -1...1.
    public var contrast: Float = 0
    /// -1 (cool) ... 1 (warm).
    public var warmth: Float = 0
    /// -1 (green) ... 1 (magenta).
    public var tint: Float = 0

    public init() {}
}

/// Where a frame sits in its source scan and how it is turned for output.
public struct FrameGeometry: Equatable, Codable, Sendable {
    /// Unit rectangle in the source image, top-left origin.
    public var crop: CGRect
    /// Clockwise quarter turns, 0...3. Applied after flips.
    public var quarterTurns: Int = 0
    public var flipH = false
    public var flipV = false

    public init(crop: CGRect) { self.crop = crop }
}

/// Per-channel density (-log10 transmittance) mapped to positive black and white.
public struct FilmAnalysis: Equatable, Codable, Sendable {
    public var dLow: SIMD3<Float>
    public var dHigh: SIMD3<Float>

    public init(dLow: SIMD3<Float>, dHigh: SIMD3<Float>) {
        self.dLow = dLow
        self.dHigh = dHigh
    }
}

/// Everything needed to render one output frame from its linear source image.
public struct FrameSpec: Equatable, Sendable {
    public var geometry: FrameGeometry
    public var filmType: FilmType
    public var analysis: FilmAnalysis
    public var adjustments: Adjustments

    public init(geometry: FrameGeometry, filmType: FilmType, analysis: FilmAnalysis, adjustments: Adjustments) {
        self.geometry = geometry
        self.filmType = filmType
        self.analysis = analysis
        self.adjustments = adjustments
    }
}
```

- [ ] **Step 3: Write the pixel buffer**

**File:** `Sources/NegativeLabCore/PixelBuffer.swift`
```swift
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
```

- [ ] **Step 4: Write shared test helpers**

**File:** `Tests/NegativeLabCoreTests/TestSupport.swift`
```swift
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
```

`TestSupport.writeTIFF` uses `Renderer`, created in Task 5; the test target will not compile until then. Tasks 2–4 are verified with `swift build` plus their tests once Task 5 lands, or by temporarily running after Task 5. (When executing in order, write Tasks 1–5 sources, then run each test file.)

- [ ] **Step 5: Build**

Run: `swift build --target NegativeLabCore`
Expected: `Build complete!`

- [ ] **Step 6: Commit**

```bash
git add Package.swift Sources Tests
git commit -m "feat: scaffold package with models and pixel buffer"
```

---

### Task 2: Film analysis (density percentiles, roll balance)

**Files:**
- Create: `Sources/NegativeLabCore/FilmAnalyzer.swift`
- Test: `Tests/NegativeLabCoreTests/FilmAnalyzerTests.swift`

**Interfaces:**
- Consumes: `PixelBuffer`, `FilmType`, `FilmAnalysis`.
- Produces: `FrameStats { low, high: SIMD3<Float> }`, `RollBalance { base, lowOffset, highOffset }`, `FilmAnalyzer.density(_:)`, `FilmAnalyzer.frameStats(buffer:region:filmType:) -> FrameStats`, `FilmAnalyzer.rollBalance(_:) -> RollBalance?`, `FilmAnalyzer.resolve(_:roll:) -> FilmAnalysis`.

Background for the implementer: a negative's transmittance `t` is brightest where the film is unexposed (scene black) and darkest where the scene was bright. Density `D = -log10(t)` is proportional to scene log-exposure. Mapping each channel's low-density percentile to black and high-density percentile to white removes the orange mask and color cast in one step. Roll balance takes the per-channel *offsets* from the whole roll (robust against a single frame dominated by one color) while each frame keeps its own overall exposure range.

- [ ] **Step 1: Write the failing tests**

**File:** `Tests/NegativeLabCoreTests/FilmAnalyzerTests.swift`
```swift
import CoreGraphics
import XCTest
@testable import NegativeLabCore

final class FilmAnalyzerTests: XCTestCase {
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    func testUniformBufferHasEqualLowAndHigh() {
        let b = PixelBuffer(width: 40, height: 40, fill: SIMD3(0.1, 0.01, 0.001))
        let s = FilmAnalyzer.frameStats(buffer: b, region: unit, filmType: .colorNegative)
        assertClose(s.low, SIMD3(1, 2, 3), 1e-4)
        assertClose(s.high, SIMD3(1, 2, 3), 1e-4)
    }

    func testPercentilesSpanTheDensityRange() {
        // Left half transmittance 1.0 (density 0), right half 0.01 (density 2).
        var b = PixelBuffer(width: 100, height: 100, fill: SIMD3(repeating: 1))
        b.fill(PixelBox(x0: 50, y0: 0, x1: 100, y1: 100), SIMD3(repeating: 0.01))
        let s = FilmAnalyzer.frameStats(buffer: b, region: unit, filmType: .colorNegative)
        assertClose(s.low, SIMD3(repeating: 0), 1e-4)
        assertClose(s.high, SIMD3(repeating: 2), 1e-4)
    }

    func testBlackAndWhiteCollapsesChannels() {
        let b = PixelBuffer(width: 40, height: 40, fill: SIMD3(0.3, 0.2, 0.1))
        let s = FilmAnalyzer.frameStats(buffer: b, region: unit, filmType: .bwNegative)
        let d = FilmAnalyzer.density(0.2)
        assertClose(s.low, SIMD3(repeating: d), 1e-4)
    }

    func testRegionIsInsetSoBordersAreIgnored() {
        // A bright 2 px border must not reach the statistics.
        var b = PixelBuffer(width: 100, height: 100, fill: SIMD3(repeating: 1))
        b.fill(PixelBox(x0: 2, y0: 2, x1: 98, y1: 98), SIMD3(repeating: 0.1))
        let s = FilmAnalyzer.frameStats(buffer: b, region: unit, filmType: .colorNegative)
        assertClose(s.low, SIMD3(repeating: 1), 1e-4)
    }

    func testResolveWithoutRollUsesFrameStats() {
        let s = FrameStats(low: SIMD3(0.2, 0.4, 0.6), high: SIMD3(1.2, 1.5, 1.9))
        let a = FilmAnalyzer.resolve(s, roll: nil)
        assertClose(a.dLow, s.low, 1e-6)
        assertClose(a.dHigh, s.high, 1e-6)
    }

    func testRollBalanceOverridesAColorSkewedFrame() {
        let normal = FrameStats(low: SIMD3(0.2, 0.4, 0.6), high: SIMD3(1.2, 1.4, 1.6))
        // Same exposure range, but the red channel is skewed by a dominant color.
        let skewed = FrameStats(low: SIMD3(0.5, 0.4, 0.6), high: SIMD3(1.5, 1.4, 1.6))
        let roll = FilmAnalyzer.rollBalance([normal, normal, skewed])!
        let a = FilmAnalyzer.resolve(skewed, roll: roll)
        // Offsets come from the roll (-0.2, 0, +0.2), centered on the frame's own mean.
        let meanLow: Float = (0.5 + 0.4 + 0.6) / 3
        assertClose(a.dLow, SIMD3(meanLow - 0.2, meanLow, meanLow + 0.2), 1e-5)
        assertClose(roll.base, SIMD3(0.2, 0.4, 0.6), 1e-6)
    }

    func testRollBalanceIsNilForNoFrames() {
        XCTAssertNil(FilmAnalyzer.rollBalance([]))
    }

    func testFlatFrameIsNotOverStretched() {
        let s = FrameStats(low: SIMD3(repeating: 1.0), high: SIMD3(repeating: 1.2))
        let a = FilmAnalyzer.resolve(s, roll: nil)
        assertClose(a.dLow, SIMD3(repeating: 1.0), 1e-5)
        assertClose(a.dHigh, SIMD3(repeating: 1.6), 1e-5)
    }

    func testFlatFrameExtendsTowardFilmBaseFirst() {
        let s = FrameStats(low: SIMD3(repeating: 1.0), high: SIMD3(repeating: 1.2))
        let roll = RollBalance(base: SIMD3(repeating: 0.8), lowOffset: .zero, highOffset: .zero)
        let a = FilmAnalyzer.resolve(s, roll: roll)
        assertClose(a.dLow, SIMD3(repeating: 0.8), 1e-5)
        assertClose(a.dHigh, SIMD3(repeating: 1.4), 1e-5)
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift build --target NegativeLabCore && swift test --filter FilmAnalyzerTests`
Expected: compile error, `cannot find 'FilmAnalyzer' in scope`.

- [ ] **Step 3: Implement**

**File:** `Sources/NegativeLabCore/FilmAnalyzer.swift`
```swift
import CoreGraphics
import Foundation

/// Density percentiles of one frame, per channel, as absolute density (-log10 transmittance).
public struct FrameStats: Equatable, Codable, Sendable {
    public var low: SIMD3<Float>
    public var high: SIMD3<Float>

    public init(low: SIMD3<Float>, high: SIMD3<Float>) {
        self.low = low
        self.high = high
    }
}

/// Color balance shared by every frame of a roll.
public struct RollBalance: Equatable, Sendable {
    /// Film base density per channel: the lowest density seen anywhere on the roll.
    public var base: SIMD3<Float>
    /// Per-channel offset of the black point from the frame's channel mean.
    public var lowOffset: SIMD3<Float>
    /// Per-channel offset of the white point from the frame's channel mean.
    public var highOffset: SIMD3<Float>

    public init(base: SIMD3<Float>, lowOffset: SIMD3<Float>, highOffset: SIMD3<Float>) {
        self.base = base
        self.lowOffset = lowOffset
        self.highOffset = highOffset
    }
}

public enum FilmAnalyzer {
    public static let minTransmittance: Float = 1e-5
    public static let lowPercentile = 0.001
    public static let highPercentile = 0.999
    /// Smallest density range a frame is stretched over; keeps flat scenes flat.
    public static let minRange: Float = 0.6
    /// Fraction of the frame ignored on each side when gathering statistics.
    public static let analysisInset: CGFloat = 0.05

    public static func density(_ t: Float) -> Float {
        -log10(max(t, minTransmittance))
    }

    public static func frameStats(buffer b: PixelBuffer, region: CGRect, filmType: FilmType) -> FrameStats {
        let inner = region.insetBy(dx: region.width * analysisInset, dy: region.height * analysisInset)
        let box = b.box(forUnit: inner)
        let count = box.width * box.height
        guard count > 0 else { return FrameStats(low: .zero, high: SIMD3(repeating: 1)) }

        var channels = [[Float]](repeating: [], count: 3)
        for c in 0..<3 { channels[c].reserveCapacity(count) }
        for y in box.y0..<box.y1 {
            for x in box.x0..<box.x1 {
                var v = b.rgb(x: x, y: y)
                if filmType == .bwNegative { v = SIMD3(repeating: (v.x + v.y + v.z) / 3) }
                channels[0].append(density(v.x))
                channels[1].append(density(v.y))
                channels[2].append(density(v.z))
            }
        }

        var low = SIMD3<Float>()
        var high = SIMD3<Float>()
        for c in 0..<3 {
            channels[c].sort()
            low[c] = pick(channels[c], lowPercentile)
            high[c] = pick(channels[c], highPercentile)
        }
        return FrameStats(low: low, high: high)
    }

    public static func rollBalance(_ stats: [FrameStats]) -> RollBalance? {
        guard !stats.isEmpty else { return nil }
        var base = SIMD3<Float>()
        var lowOffset = SIMD3<Float>()
        var highOffset = SIMD3<Float>()
        for c in 0..<3 {
            base[c] = stats.map { $0.low[c] }.min()!
            lowOffset[c] = median(stats.map { $0.low[c] - mean($0.low) })
            highOffset[c] = median(stats.map { $0.high[c] - mean($0.high) })
        }
        return RollBalance(base: base, lowOffset: lowOffset, highOffset: highOffset)
    }

    public static func resolve(_ stats: FrameStats, roll: RollBalance?) -> FilmAnalysis {
        let frameLow = mean(stats.low)
        let frameHigh = mean(stats.high)
        var dLow = stats.low
        var dHigh = stats.high
        var baseMean = frameLow
        if let roll {
            dLow = SIMD3(repeating: frameLow) + roll.lowOffset
            dHigh = SIMD3(repeating: frameHigh) + roll.highOffset
            baseMean = min(frameLow, mean(roll.base))
        }
        let range = frameHigh - frameLow
        if range < minRange {
            let deficit = minRange - range
            let down = min(deficit, frameLow - baseMean)
            dLow -= SIMD3(repeating: down)
            dHigh += SIMD3(repeating: deficit - down)
        }
        return FilmAnalysis(dLow: dLow, dHigh: dHigh)
    }

    static func mean(_ v: SIMD3<Float>) -> Float { (v.x + v.y + v.z) / 3 }

    static func median(_ v: [Float]) -> Float {
        let s = v.sorted()
        return s[s.count / 2]
    }

    static func pick(_ sorted: [Float], _ p: Double) -> Float {
        sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }
}
```

- [ ] **Step 4: Run tests**

Run: `swift test --filter FilmAnalyzerTests`
Expected: 9 tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/NegativeLabCore/FilmAnalyzer.swift Tests/NegativeLabCoreTests/FilmAnalyzerTests.swift
git commit -m "feat: add film density analysis and roll balance"
```

---

### Task 3: Tone mapper and LUT

**Files:**
- Create: `Sources/NegativeLabCore/ToneMapper.swift`
- Test: `Tests/NegativeLabCoreTests/ToneMapperTests.swift`

**Interfaces:**
- Consumes: `FilmAnalysis`, `Adjustments`, `FilmAnalyzer.density`.
- Produces: `ToneMapper(analysis:adjustments:)`, `.value(_ t: Float, channel: Int) -> Float` (linear positive, 0…1), `.lutData(size:) -> Data` (RGB float triplets over input domain 0…1), `ToneMapper.sCurve(_:k:)`.

- [ ] **Step 1: Write the failing tests**

**File:** `Tests/NegativeLabCoreTests/ToneMapperTests.swift`
```swift
import XCTest
@testable import NegativeLabCore

final class ToneMapperTests: XCTestCase {
    let analysis = FilmAnalysis(dLow: SIMD3(0.2, 0.4, 0.6), dHigh: SIMD3(1.2, 1.4, 1.6))

    func transmittance(_ density: Float) -> Float { pow(10, -density) }

    func testEndpointsMapToBlackAndWhite() {
        let m = ToneMapper(analysis: analysis, adjustments: Adjustments())
        for c in 0..<3 {
            XCTAssertEqual(m.value(transmittance(analysis.dLow[c]), channel: c), 0, accuracy: 1e-4)
            XCTAssertEqual(m.value(transmittance(analysis.dHigh[c]), channel: c), 1, accuracy: 1e-4)
        }
    }

    func testMidDensityIsNeutralAcrossChannels() {
        let m = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let mids = (0..<3).map { m.value(transmittance((analysis.dLow[$0] + analysis.dHigh[$0]) / 2), channel: $0) }
        XCTAssertEqual(mids[0], mids[1], accuracy: 1e-4)
        XCTAssertEqual(mids[1], mids[2], accuracy: 1e-4)
        XCTAssertEqual(mids[0], pow(0.5, ToneMapper.displayGamma), accuracy: 1e-3)
    }

    func testDenserNegativeIsBrighterPositive() {
        let m = ToneMapper(analysis: analysis, adjustments: Adjustments())
        var previous: Float = 2
        for i in 1...50 {
            let v = m.value(Float(i) / 50, channel: 0)
            XCTAssertLessThanOrEqual(v, previous)
            previous = v
        }
    }

    func testExposureBrightens() {
        var adj = Adjustments()
        let t = transmittance(0.7)
        let before = ToneMapper(analysis: analysis, adjustments: adj).value(t, channel: 0)
        adj.exposure = 1
        XCTAssertGreaterThan(ToneMapper(analysis: analysis, adjustments: adj).value(t, channel: 0), before)
    }

    func testContrastDarkensShadowsAndBrightensHighlights() {
        var adj = Adjustments()
        adj.contrast = 1
        let flat = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let punchy = ToneMapper(analysis: analysis, adjustments: adj)
        XCTAssertLessThan(punchy.value(transmittance(0.45), channel: 0), flat.value(transmittance(0.45), channel: 0))
        XCTAssertGreaterThan(punchy.value(transmittance(0.95), channel: 0), flat.value(transmittance(0.95), channel: 0))
    }

    func testWarmthRaisesRedAndLowersBlue() {
        var adj = Adjustments()
        adj.warmth = 1
        let neutral = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let warm = ToneMapper(analysis: analysis, adjustments: adj)
        XCTAssertGreaterThan(warm.value(transmittance(0.7), channel: 0), neutral.value(transmittance(0.7), channel: 0))
        XCTAssertLessThan(warm.value(transmittance(1.1), channel: 2), neutral.value(transmittance(1.1), channel: 2))
    }

    func testTintLowersGreen() {
        var adj = Adjustments()
        adj.tint = 1
        let neutral = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let magenta = ToneMapper(analysis: analysis, adjustments: adj)
        XCTAssertLessThan(magenta.value(transmittance(0.9), channel: 1), neutral.value(transmittance(0.9), channel: 1))
    }

    func testLutMatchesValueFunction() {
        let m = ToneMapper(analysis: analysis, adjustments: Adjustments())
        let size = 256
        let data = m.lutData(size: size)
        XCTAssertEqual(data.count, size * 3 * MemoryLayout<Float>.size)
        let floats = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        for i in [0, 1, 37, 128, 255] {
            let t = Float(i) / Float(size - 1)
            for c in 0..<3 {
                XCTAssertEqual(floats[i * 3 + c], m.value(t, channel: c), accuracy: 1e-6)
            }
        }
    }

    func testSCurveIsSymmetricAndFixedAtEnds() {
        XCTAssertEqual(ToneMapper.sCurve(0, k: 1.5), 0, accuracy: 1e-6)
        XCTAssertEqual(ToneMapper.sCurve(1, k: 1.5), 1, accuracy: 1e-6)
        XCTAssertEqual(ToneMapper.sCurve(0.5, k: 1.5), 0.5, accuracy: 1e-6)
        XCTAssertEqual(ToneMapper.sCurve(0.3, k: 1.5) + ToneMapper.sCurve(0.7, k: 1.5), 1, accuracy: 1e-5)
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter ToneMapperTests`
Expected: compile error, `cannot find 'ToneMapper' in scope`.

- [ ] **Step 3: Implement**

**File:** `Sources/NegativeLabCore/ToneMapper.swift`
```swift
import Foundation

/// Maps negative transmittance (linear, per channel) to a linear positive value in 0...1.
///
/// Steps: density → normalize between the analysis black/white densities → user offsets
/// → S-curve → display gamma decode. The normalized value behaves like a log-encoded
/// image, so offsets act as exposure / white-balance gains.
public struct ToneMapper: Sendable {
    public static let baseContrast: Float = 1.15
    /// Normalized units per stop of exposure adjustment.
    public static let exposureScale: Float = 0.15
    /// Normalized units at full warmth/tint.
    public static let colorScale: Float = 0.05
    public static let displayGamma: Float = 2.2

    public let analysis: FilmAnalysis
    public let adjustments: Adjustments
    private let offsets: SIMD3<Float>
    private let k: Float

    public init(analysis: FilmAnalysis, adjustments: Adjustments) {
        self.analysis = analysis
        self.adjustments = adjustments
        let w = adjustments.warmth * Self.colorScale
        let t = adjustments.tint * Self.colorScale
        offsets = SIMD3(repeating: adjustments.exposure * Self.exposureScale)
            + SIMD3(w, 0, -w)
            + SIMD3(t / 2, -t, t / 2)
        k = Self.baseContrast * pow(2, adjustments.contrast)
    }

    /// Symmetric S-curve on 0...1; k > 1 adds contrast, k = 1 is identity.
    public static func sCurve(_ x: Float, k: Float) -> Float {
        let c = min(max(x, 0), 1)
        return c < 0.5 ? 0.5 * pow(2 * c, k) : 1 - 0.5 * pow(2 * (1 - c), k)
    }

    public func value(_ t: Float, channel c: Int) -> Float {
        let d = FilmAnalyzer.density(t)
        let range = max(analysis.dHigh[c] - analysis.dLow[c], 1e-4)
        let n = (d - analysis.dLow[c]) / range + offsets[c]
        return pow(Self.sCurve(n, k: k), Self.displayGamma)
    }

    /// RGB float triplets sampling `value` over input 0...1, for `CIColorCurves`.
    public func lutData(size: Int = 4096) -> Data {
        var lut = [Float](repeating: 0, count: size * 3)
        for i in 0..<size {
            let t = Float(i) / Float(size - 1)
            lut[i * 3] = value(t, channel: 0)
            lut[i * 3 + 1] = value(t, channel: 1)
            lut[i * 3 + 2] = value(t, channel: 2)
        }
        return lut.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
```

- [ ] **Step 4: Run tests**

Run: `swift test --filter ToneMapperTests`
Expected: 9 tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/NegativeLabCore/ToneMapper.swift Tests/NegativeLabCoreTests/ToneMapperTests.swift
git commit -m "feat: add tone mapper and LUT builder"
```

---

### Task 4: Frame detection and half-frame split

**Files:**
- Create: `Sources/NegativeLabCore/FrameDetector.swift`
- Test: `Tests/NegativeLabCoreTests/FrameDetectorTests.swift`

**Interfaces:**
- Consumes: `PixelBuffer`, `PixelBox`.
- Produces: `FrameDetection { frame: CGRect, confident: Bool }`, `HalfSplit { position: CGFloat, gap: CGFloat, confident: Bool, horizontal: Bool }`, `FrameDetector.detectFrame(in:) -> FrameDetection`, `FrameDetector.splitHalfFrame(in:frame:) -> HalfSplit`, `FrameDetector.halfRects(frame:split:) -> [CGRect]` (always 2 rects, left/top first).

Model of a camera scan: the film holder is near-black; unexposed film (rebate, and the gap between frames) is the brightest film area; the picture is darker than that. Detection: trim dark holder from each edge, then trim a bright rebate band from each edge. A bright band that never ends within 10% of the dimension is treated as picture content (for example a night sky), not rebate. `position` and `gap` in `HalfSplit` are in unit coordinates of the whole source image along the split axis.

- [ ] **Step 1: Write the failing tests**

**File:** `Tests/NegativeLabCoreTests/FrameDetectorTests.swift`
```swift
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
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter FrameDetectorTests`
Expected: compile error, `cannot find 'FrameDetector' in scope`.

- [ ] **Step 3: Implement**

**File:** `Sources/NegativeLabCore/FrameDetector.swift`
```swift
import CoreGraphics
import Foundation

public struct FrameDetection: Equatable, Sendable {
    /// Picture area as a unit rectangle, top-left origin.
    public var frame: CGRect
    /// False when detection fell back to a default.
    public var confident: Bool

    public init(frame: CGRect, confident: Bool) {
        self.frame = frame
        self.confident = confident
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
    /// A line is holder when its bright (90th percentile) pixels are below this fraction of the scan's bright level.
    static let holderThreshold: Float = 0.08
    /// A line is unexposed film when its median is at least this fraction of film base.
    static let rebateThreshold: Float = 0.85
    /// Rebate is never wider than this fraction of the dimension.
    static let maxRebate = 0.10
    static let edgeInset: CGFloat = 0.005
    static let minArea: CGFloat = 0.30
    /// A gap wider than this fraction of the frame is picture content, not a gap.
    static let maxGap = 0.10
    public static let fallbackFrame = CGRect(x: 0.02, y: 0.02, width: 0.96, height: 0.96)

    public static func detectFrame(in b: PixelBuffer) -> FrameDetection {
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

        // 2. Trim the bright rebate.
        let brightLimit = rebateThreshold * percentile(b, box, 0.99)
        let (left, right) = trimBright(profile(b, box, columns: true, q: 0.5), atLeast: brightLimit)
        let (top, bottom) = trimBright(profile(b, box, columns: false, q: 0.5), atLeast: brightLimit)
        box = PixelBox(x0: box.x0 + left, y0: box.y0 + top, x1: box.x1 - right, y1: box.y1 - bottom)

        let rect = b.unitRect(for: box)
        guard rect.width * rect.height >= minArea else { return fallback }
        return FrameDetection(
            frame: rect.insetBy(dx: rect.width * edgeInset, dy: rect.height * edgeInset),
            confident: true
        )
    }

    public static func splitHalfFrame(in b: PixelBuffer, frame: CGRect) -> HalfSplit {
        let box = b.box(forUnit: frame)
        let horizontal = box.width >= box.height
        let center = horizontal ? frame.midX : frame.midY
        let fallback = HalfSplit(position: center, gap: 0, confident: false, horizontal: horizontal)

        let raw = profile(b, box, columns: horizontal, q: 0.5)
        let n = raw.count
        guard n >= 20 else { return fallback }
        let smooth = boxBlur(raw, radius: max(1, n / 200))
        let lo = Int(Double(n) * 0.35)
        let hi = Int(Double(n) * 0.65)
        guard let peakIndex = (lo..<hi).max(by: { smooth[$0] < smooth[$1] }) else { return fallback }
        let peak = smooth[peakIndex]
        let base = percentile(b, box, 0.99)
        guard base > 0, peak >= rebateThreshold * base else { return fallback }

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

    /// Count of leading and trailing entries at or above `limit`. A run that does not end
    /// within `maxRebate` of the length is picture content and counts as zero.
    static func trimBright(_ p: [Float], atLeast limit: Float) -> (Int, Int) {
        let cap = Int(Double(p.count) * maxRebate)
        var lo = 0
        while lo < cap, p[lo] >= limit { lo += 1 }
        if lo >= cap { lo = 0 }
        var hi = 0
        while hi < cap, p[p.count - 1 - hi] >= limit { hi += 1 }
        if hi >= cap { hi = 0 }
        return (lo, hi)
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
```

- [ ] **Step 4: Run tests**

Run: `swift test --filter FrameDetectorTests`
Expected: 10 tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/NegativeLabCore/FrameDetector.swift Tests/NegativeLabCoreTests/FrameDetectorTests.swift
git commit -m "feat: add frame detection and half-frame split"
```

---

### Task 5: Renderer and file loading

**Files:**
- Create: `Sources/NegativeLabCore/Renderer.swift`, `Sources/NegativeLabCore/RawLoader.swift`
- Test: `Tests/NegativeLabCoreTests/RendererTests.swift`

**Interfaces:**
- Consumes: `PixelBuffer`.
- Produces: `Renderer.shared` with `.context`, `.workingSpace`, `Renderer.inversionSpace`, `Renderer.sRGB`, `Renderer.adobeRGB`, `.image(from: PixelBuffer) -> CIImage`, `.pixelBuffer(from: CIImage) -> PixelBuffer`, `.rasterize(_:) -> CIImage?`, `.cgImage(_:format:colorSpace:) -> CGImage?`; `RawLoader.isSupported(_:)`, `RawLoader.load(url:maxLongEdge:) throws -> CIImage` (linear, oriented, extent origin at 0,0), `RawLoader.LoadError.unreadable(URL)`.

- [ ] **Step 1: Write the failing tests**

**File:** `Tests/NegativeLabCoreTests/RendererTests.swift`
```swift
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
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter RendererTests`
Expected: compile error, `cannot find 'Renderer' in scope`.

- [ ] **Step 3: Implement the renderer**

**File:** `Sources/NegativeLabCore/Renderer.swift`
```swift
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
```

- [ ] **Step 4: Implement the loader**

**File:** `Sources/NegativeLabCore/RawLoader.swift`
```swift
import CoreGraphics
import CoreImage
import Foundation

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

    static func atOrigin(_ image: CIImage) -> CIImage {
        let e = image.extent
        return image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    }
}
```

- [ ] **Step 5: Run tests**

Run: `swift test --filter RendererTests`
Expected: 5 tests pass. Then run `swift test` — all tests from Tasks 2–5 pass.

- [ ] **Step 6: Commit**

```bash
git add Sources/NegativeLabCore/Renderer.swift Sources/NegativeLabCore/RawLoader.swift Tests/NegativeLabCoreTests/RendererTests.swift
git commit -m "feat: add renderer and scan file loader"
```

---

### Task 6: Negative converter

**Files:**
- Create: `Sources/NegativeLabCore/NegativeConverter.swift`
- Test: `Tests/NegativeLabCoreTests/NegativeConverterTests.swift`

**Interfaces:**
- Consumes: `FrameSpec`, `FrameGeometry`, `ToneMapper`, `Renderer.inversionSpace`.
- Produces: `NegativeConverter.crop(_:unit:) -> CIImage`, `NegativeConverter.orient(_:geometry:) -> CIImage`, `NegativeConverter.positive(from:spec:) -> CIImage` (linear positive in the working space, extent origin at 0,0).

- [ ] **Step 1: Write the failing tests**

**File:** `Tests/NegativeLabCoreTests/NegativeConverterTests.swift`
```swift
import CoreImage
import XCTest
@testable import NegativeLabCore

final class NegativeConverterTests: XCTestCase {
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    let base = SIMD3<Float>(0.8, 0.5, 0.3)

    /// Three vertical strips at 0, 0.5 and 1.0 density above an orange film base.
    func stripNegative() -> PixelBuffer {
        var b = PixelBuffer(width: 30, height: 10, fill: base)
        b.fill(PixelBox(x0: 10, y0: 0, x1: 20, y1: 10), base * pow(10, -0.5))
        b.fill(PixelBox(x0: 20, y0: 0, x1: 30, y1: 10), base * pow(10, -1.0))
        return b
    }

    func analysis() -> FilmAnalysis {
        let d = SIMD3<Float>(FilmAnalyzer.density(base.x), FilmAnalyzer.density(base.y), FilmAnalyzer.density(base.z))
        return FilmAnalysis(dLow: d, dHigh: d + SIMD3(repeating: 1))
    }

    func render(_ b: PixelBuffer, _ spec: FrameSpec) -> PixelBuffer {
        Renderer.shared.pixelBuffer(from: NegativeConverter.positive(from: Renderer.shared.image(from: b), spec: spec))
    }

    func testOrangeNegativeBecomesNeutralGrayScale() {
        let spec = FrameSpec(geometry: FrameGeometry(crop: unit), filmType: .colorNegative, analysis: analysis(), adjustments: Adjustments())
        let out = render(stripNegative(), spec)
        XCTAssertEqual(out.width, 30)
        assertClose(out.rgb(x: 5, y: 5), SIMD3(repeating: 0), 5e-3)
        assertClose(out.rgb(x: 15, y: 5), SIMD3(repeating: pow(0.5, 2.2)), 5e-3)
        assertClose(out.rgb(x: 25, y: 5), SIMD3(repeating: 1), 5e-3)
    }

    func testBlackAndWhiteOutputIsGray() {
        let b = PixelBuffer(width: 10, height: 10, fill: SIMD3(0.3, 0.2, 0.1))
        let d = FilmAnalyzer.density(0.2)
        let a = FilmAnalysis(dLow: SIMD3(repeating: d - 0.5), dHigh: SIMD3(repeating: d + 0.5))
        let spec = FrameSpec(geometry: FrameGeometry(crop: unit), filmType: .bwNegative, analysis: a, adjustments: Adjustments())
        let p = render(b, spec).rgb(x: 5, y: 5)
        XCTAssertEqual(p.x, p.y, accuracy: 2e-3)
        XCTAssertEqual(p.y, p.z, accuracy: 2e-3)
        XCTAssertEqual(p.x, pow(0.5, 2.2), accuracy: 5e-3)
    }

    func testCropUsesTopLeftUnitCoordinates() {
        var b = PixelBuffer(width: 20, height: 10, fill: SIMD3(repeating: 0.1))
        b.fill(PixelBox(x0: 10, y0: 0, x1: 20, y1: 5), SIMD3(repeating: 0.9)) // top-right quadrant
        let cropped = NegativeConverter.crop(Renderer.shared.image(from: b), unit: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        XCTAssertEqual(cropped.extent, CGRect(x: 0, y: 0, width: 10, height: 5))
        assertClose(Renderer.shared.pixelBuffer(from: cropped).rgb(x: 4, y: 2), SIMD3(repeating: 0.9), 1e-3)
    }

    func testQuarterTurnIsClockwise() {
        // Left half bright. After one clockwise turn the bright half is on top.
        var b = PixelBuffer(width: 20, height: 10, fill: SIMD3(repeating: 0.1))
        b.fill(PixelBox(x0: 0, y0: 0, x1: 10, y1: 10), SIMD3(repeating: 0.9))
        var g = FrameGeometry(crop: unit)
        g.quarterTurns = 1
        let turned = NegativeConverter.orient(Renderer.shared.image(from: b), geometry: g)
        XCTAssertEqual(turned.extent, CGRect(x: 0, y: 0, width: 10, height: 20))
        let out = Renderer.shared.pixelBuffer(from: turned)
        assertClose(out.rgb(x: 5, y: 2), SIMD3(repeating: 0.9), 1e-3)
        assertClose(out.rgb(x: 5, y: 17), SIMD3(repeating: 0.1), 1e-3)
    }

    func testHorizontalFlip() {
        var b = PixelBuffer(width: 20, height: 10, fill: SIMD3(repeating: 0.1))
        b.fill(PixelBox(x0: 0, y0: 0, x1: 10, y1: 10), SIMD3(repeating: 0.9))
        var g = FrameGeometry(crop: unit)
        g.flipH = true
        let out = Renderer.shared.pixelBuffer(from: NegativeConverter.orient(Renderer.shared.image(from: b), geometry: g))
        assertClose(out.rgb(x: 15, y: 5), SIMD3(repeating: 0.9), 1e-3)
        assertClose(out.rgb(x: 4, y: 5), SIMD3(repeating: 0.1), 1e-3)
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter NegativeConverterTests`
Expected: compile error, `cannot find 'NegativeConverter' in scope`.

- [ ] **Step 3: Implement**

**File:** `Sources/NegativeLabCore/NegativeConverter.swift`
```swift
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

public enum NegativeConverter {
    /// Crops to a unit rectangle (top-left origin) and moves the result to the origin.
    public static func crop(_ image: CIImage, unit: CGRect) -> CIImage {
        let e = image.extent
        let rect = CGRect(
            x: e.minX + unit.minX * e.width,
            y: e.minY + (1 - unit.maxY) * e.height,
            width: unit.width * e.width,
            height: unit.height * e.height
        ).integral.intersection(e)
        return atOrigin(image.cropped(to: rect))
    }

    /// Applies flips, then clockwise quarter turns.
    public static func orient(_ image: CIImage, geometry g: FrameGeometry) -> CIImage {
        var t = CGAffineTransform.identity
        if g.flipH { t = t.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
        if g.flipV { t = t.concatenating(CGAffineTransform(scaleX: 1, y: -1)) }
        // Clockwise in Core Image's y-up space: (x, y) -> (y, -x). Exact integers avoid drift.
        let quarter = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        for _ in 0..<(((g.quarterTurns % 4) + 4) % 4) { t = t.concatenating(quarter) }
        return t.isIdentity ? image : atOrigin(image.transformed(by: t))
    }

    /// Converts a linear negative to a linear positive for one output frame.
    public static func positive(from linear: CIImage, spec: FrameSpec) -> CIImage {
        var image = crop(linear, unit: spec.geometry.crop)

        if spec.filmType == .bwNegative {
            let mono = CIFilter.colorMatrix()
            let third = CIVector(x: 1.0 / 3, y: 1.0 / 3, z: 1.0 / 3, w: 0)
            mono.inputImage = image
            mono.rVector = third
            mono.gVector = third
            mono.bVector = third
            mono.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            mono.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            image = mono.outputImage ?? image
        }

        let curves = CIFilter.colorCurves()
        curves.inputImage = image
        curves.curvesData = ToneMapper(analysis: spec.analysis, adjustments: spec.adjustments).lutData()
        curves.curvesDomain = CIVector(x: 0, y: 1)
        curves.colorSpace = Renderer.inversionSpace
        image = curves.outputImage ?? image

        return orient(image, geometry: spec.geometry)
    }

    static func atOrigin(_ image: CIImage) -> CIImage {
        let e = image.extent
        return image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    }
}
```

- [ ] **Step 4: Run tests**

Run: `swift test --filter NegativeConverterTests`
Expected: 5 tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/NegativeLabCore/NegativeConverter.swift Tests/NegativeLabCoreTests/NegativeConverterTests.swift
git commit -m "feat: add negative to positive converter"
```

---

### Task 7: Exporter

**Files:**
- Create: `Sources/NegativeLabCore/Exporter.swift`
- Test: `Tests/NegativeLabCoreTests/ExporterTests.swift`

**Interfaces:**
- Consumes: `Renderer`.
- Produces: `ExportFormat { tiff16, jpeg }` with `.fileExtension`, `.label`; `ExportOptions(format:jpegQuality:)`; `Exporter.outputName(source:halfIndex:) -> String`; `Exporter.uniqueURL(directory:baseName:ext:reserved:) -> URL`; `Exporter.sourceMetadata(_:) -> [CFString: Any]`; `Exporter.write(_:to:options:metadata:) throws`; `Exporter.ExportError`.

- [ ] **Step 1: Write the failing tests**

**File:** `Tests/NegativeLabCoreTests/ExporterTests.swift`
```swift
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
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter ExporterTests`
Expected: compile error, `cannot find 'Exporter' in scope`.

- [ ] **Step 3: Implement**

**File:** `Sources/NegativeLabCore/Exporter.swift`
```swift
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
```

- [ ] **Step 4: Run tests**

Run: `swift test --filter ExporterTests`
Expected: 5 tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/NegativeLabCore/Exporter.swift Tests/NegativeLabCoreTests/ExporterTests.swift
git commit -m "feat: add TIFF and JPEG exporter"
```

---

### Task 8: Pipeline orchestration and end-to-end test

**Files:**
- Create: `Sources/NegativeLabCore/Pipeline.swift`
- Test: `Tests/NegativeLabCoreTests/PipelineTests.swift`

**Interfaces:**
- Consumes: everything above.
- Produces: `DetectedFrame { halfIndex: Int?, crop: CGRect, stats: FrameStats, needsReview: Bool }`; `SourceAnalysis { proxy: CIImage, frameRect: CGRect, split: HalfSplit?, frames: [DetectedFrame] }`; `Pipeline.proxyLongEdge`; `Pipeline.analyze(url:format:filmType:) throws -> SourceAnalysis`; `Pipeline.stats(proxy:crop:filmType:) -> FrameStats`; `Pipeline.resolveAll(_:rollConsistency:) -> [FilmAnalysis]`; `Pipeline.renderCGImage(linear:spec:) -> CGImage?` (8-bit sRGB); `Pipeline.export(url:spec:to:options:) throws`.

- [ ] **Step 1: Write the failing tests**

**File:** `Tests/NegativeLabCoreTests/PipelineTests.swift`
```swift
import CoreImage
import XCTest
@testable import NegativeLabCore

final class PipelineTests: XCTestCase {
    let base = SIMD3<Float>(0.8, 0.5, 0.3)
    let gamma = SIMD3<Float>(0.9, 1.0, 1.1)
    let levels: [Float] = [0.2, 0.5, 0.8, 1.1]

    /// Orange-masked negative of four neutral gray bars, with a different contrast per channel.
    func barScan() -> PixelBuffer {
        TestSupport.scan(base: base, image: { [base, gamma, levels] x, _ in
            let bar = min(3, (x - 30) * 4 / 240)
            let l = levels[bar]
            return SIMD3(base.x * pow(10, -gamma.x * l), base.y * pow(10, -gamma.y * l), base.z * pow(10, -gamma.z * l))
        })
    }

    func writeScan(_ buffer: PixelBuffer, name: String = "scan.tif") throws -> URL {
        let url = TestSupport.tempDir().appendingPathComponent(name)
        try TestSupport.writeTIFF(buffer, to: url)
        return url
    }

    func testFullFrameScanConvertsToNeutralGrayBars() throws {
        let url = try writeScan(barScan())
        let analysis = try Pipeline.analyze(url: url, format: .full, filmType: .colorNegative)
        XCTAssertEqual(analysis.frames.count, 1)
        let frame = analysis.frames[0]
        XCTAssertNil(frame.halfIndex)
        XCTAssertFalse(frame.needsReview)
        XCTAssertEqual(frame.crop.minX, 0.1, accuracy: 0.012)
        XCTAssertEqual(frame.crop.maxY, 0.85, accuracy: 0.012)

        let resolved = Pipeline.resolveAll([frame.stats], rollConsistency: true)
        let spec = FrameSpec(geometry: FrameGeometry(crop: frame.crop), filmType: .colorNegative,
                             analysis: resolved[0], adjustments: Adjustments())
        let out = TestSupport.tempDir().appendingPathComponent("out.tif")
        try Pipeline.export(url: url, spec: spec, to: out, options: ExportOptions(format: .tiff16))

        let result = Renderer.shared.pixelBuffer(from: try RawLoader.load(url: out))
        XCTAssertEqual(result.width, 238, accuracy: 4)
        var previous: Float = -1
        var values: [Float] = []
        for bar in 0..<4 {
            let p = result.rgb(x: result.width * (2 * bar + 1) / 8, y: result.height / 2)
            XCTAssertEqual(p.x, p.y, accuracy: 0.02, "bar \(bar) is neutral")
            XCTAssertEqual(p.y, p.z, accuracy: 0.02, "bar \(bar) is neutral")
            XCTAssertGreaterThan(p.y, previous)
            previous = p.y
            values.append(p.y)
        }
        XCTAssertLessThan(values[0], 0.02)
        XCTAssertGreaterThan(values[3], 0.95)
    }

    func testHalfFrameScanYieldsTwoFrames() throws {
        // Picture area x 30..<270; unexposed gap at x 146..<154.
        let scan = TestSupport.scan(image: { x, y in
            (146..<154).contains(x) ? SIMD3(repeating: 0.8) : SIMD3(repeating: TestSupport.pattern(x, y))
        })
        let analysis = try Pipeline.analyze(url: try writeScan(scan), format: .half, filmType: .colorNegative)
        XCTAssertEqual(analysis.frames.map(\.halfIndex), [0, 1])
        XCTAssertEqual(analysis.split?.confident, true)
        XCTAssertFalse(analysis.frames[0].needsReview)
        XCTAssertEqual(analysis.frames[0].crop.maxX, 146.0 / 300.0, accuracy: 0.012)
        XCTAssertEqual(analysis.frames[1].crop.minX, 154.0 / 300.0, accuracy: 0.012)
    }

    func testHalfFrameWithoutGapIsFlaggedForReview() throws {
        let analysis = try Pipeline.analyze(url: try writeScan(TestSupport.scan()), format: .half, filmType: .colorNegative)
        XCTAssertEqual(analysis.frames.count, 2)
        XCTAssertTrue(analysis.frames[0].needsReview)
        XCTAssertEqual(analysis.frames[0].crop.maxX, 0.5, accuracy: 0.01)
    }

    func testRollConsistencyToggleChangesResolution() {
        let a = FrameStats(low: SIMD3(0.2, 0.4, 0.6), high: SIMD3(1.2, 1.4, 1.6))
        let b = FrameStats(low: SIMD3(0.5, 0.4, 0.6), high: SIMD3(1.5, 1.4, 1.6))
        let independent = Pipeline.resolveAll([a, a, b], rollConsistency: false)
        let roll = Pipeline.resolveAll([a, a, b], rollConsistency: true)
        assertClose(independent[2].dLow, b.low, 1e-6)
        XCTAssertNotEqual(roll[2].dLow, b.low)
        XCTAssertEqual(roll.count, 3)
    }

    func testRenderCGImageProducesEightBitPreview() throws {
        let url = try writeScan(barScan())
        let analysis = try Pipeline.analyze(url: url, format: .full, filmType: .colorNegative)
        let spec = FrameSpec(geometry: FrameGeometry(crop: analysis.frames[0].crop), filmType: .colorNegative,
                             analysis: Pipeline.resolveAll([analysis.frames[0].stats], rollConsistency: false)[0],
                             adjustments: Adjustments())
        let cg = try XCTUnwrap(Pipeline.renderCGImage(linear: analysis.proxy, spec: spec))
        XCTAssertEqual(cg.bitsPerComponent, 8)
        XCTAssertEqual(cg.width, 238, accuracy: 4)
    }

    func testAnalyzeMissingFileThrows() {
        XCTAssertThrowsError(try Pipeline.analyze(url: URL(fileURLWithPath: "/nonexistent/a.dng"), format: .full, filmType: .colorNegative))
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter PipelineTests`
Expected: compile error, `cannot find 'Pipeline' in scope`.

- [ ] **Step 3: Implement**

**File:** `Sources/NegativeLabCore/Pipeline.swift`
```swift
import CoreGraphics
import CoreImage
import Foundation

/// One output frame found in a scan.
public struct DetectedFrame {
    /// nil for full frame; 0 (left/top) or 1 (right/bottom) for half frame.
    public var halfIndex: Int?
    public var crop: CGRect
    public var stats: FrameStats
    /// True when frame or split detection fell back to a default.
    public var needsReview: Bool
}

/// Result of analyzing one scan file.
public struct SourceAnalysis {
    /// Linear proxy of the whole scan, bitmap-backed, long edge at most `Pipeline.proxyLongEdge`.
    public var proxy: CIImage
    public var frameRect: CGRect
    public var split: HalfSplit?
    public var frames: [DetectedFrame]
}

public enum Pipeline {
    public static let proxyLongEdge = 1024

    public static func analyze(url: URL, format: FrameFormat, filmType: FilmType) throws -> SourceAnalysis {
        let loaded = try RawLoader.load(url: url, maxLongEdge: proxyLongEdge)
        guard let proxy = Renderer.shared.rasterize(loaded) else { throw RawLoader.LoadError.unreadable(url) }
        let buffer = Renderer.shared.pixelBuffer(from: proxy)

        let detection = FrameDetector.detectFrame(in: buffer)
        var split: HalfSplit?
        var crops: [(Int?, CGRect)] = [(nil, detection.frame)]
        var needsReview = !detection.confident
        if format == .half {
            let s = FrameDetector.splitHalfFrame(in: buffer, frame: detection.frame)
            let rects = FrameDetector.halfRects(frame: detection.frame, split: s)
            split = s
            crops = [(0, rects[0]), (1, rects[1])]
            needsReview = needsReview || !s.confident
        }
        let frames = crops.map { half, crop in
            DetectedFrame(
                halfIndex: half,
                crop: crop,
                stats: FilmAnalyzer.frameStats(buffer: buffer, region: crop, filmType: filmType),
                needsReview: needsReview
            )
        }
        return SourceAnalysis(proxy: proxy, frameRect: detection.frame, split: split, frames: frames)
    }

    /// Statistics for a (manually changed) crop of an already loaded proxy.
    public static func stats(proxy: CIImage, crop: CGRect, filmType: FilmType) -> FrameStats {
        FilmAnalyzer.frameStats(buffer: Renderer.shared.pixelBuffer(from: proxy), region: crop, filmType: filmType)
    }

    /// Black/white densities for every frame; with roll consistency the color balance is shared.
    public static func resolveAll(_ stats: [FrameStats], rollConsistency: Bool) -> [FilmAnalysis] {
        let roll = rollConsistency ? FilmAnalyzer.rollBalance(stats) : nil
        return stats.map { FilmAnalyzer.resolve($0, roll: roll) }
    }

    /// 8-bit sRGB rendering for on-screen previews.
    public static func renderCGImage(linear: CIImage, spec: FrameSpec) -> CGImage? {
        Renderer.shared.cgImage(NegativeConverter.positive(from: linear, spec: spec), format: .RGBA8, colorSpace: Renderer.sRGB)
    }

    /// Full-resolution conversion of one frame, written to `destination`.
    public static func export(url: URL, spec: FrameSpec, to destination: URL, options: ExportOptions) throws {
        let linear = try RawLoader.load(url: url)
        let positive = NegativeConverter.positive(from: linear, spec: spec)
        try Exporter.write(positive, to: destination, options: options, metadata: Exporter.sourceMetadata(url))
    }
}
```

- [ ] **Step 4: Run all tests**

Run: `swift test`
Expected: all test suites pass (FilmAnalyzer 9, ToneMapper 9, FrameDetector 10, Renderer 5, NegativeConverter 5, Exporter 5, Pipeline 6).

- [ ] **Step 5: Commit**

```bash
git add Sources/NegativeLabCore/Pipeline.swift Tests/NegativeLabCoreTests/PipelineTests.swift
git commit -m "feat: add pipeline orchestration with end-to-end test"
```

---

### Task 9: App model

**Files:**
- Create: `Sources/NegativeLab/NegativeLabApp.swift`, `Sources/NegativeLab/AppModel.swift`

**Interfaces:**
- Consumes: `Pipeline`, `RawLoader`, `Renderer`, `Exporter`, `FrameDetector.halfRects`, model types.
- Produces (used by the views in Task 10): `ScanSource`, `FilmFrame`, `CropEdge`, `AppModel` with published `sources`, `frames`, `filmType`, `format`, `rollConsistency`, `selection`, `status`, `exportErrors`, `hiResVersion`, and methods `add(urls:)`, `handleDrop(_:)`, `openPanel()`, `setFilmType(_:)`, `setFormat(_:)`, `setRollConsistency(_:)`, `removeAll()`, `frame(_:)`, `source(_:)`, `name(for:)`, `update(_:_:)`, `applyAdjustmentsToAll(from:)`, `nudge(_:edge:inward:)`, `setSplit(sourceID:position:)`, `loadHiRes(for:)`, `editorImage(for:)`, `select(offset:)`, `exportAll(to:options:)`.

Behavior notes: analysis runs four files at a time; because roll consistency needs every frame's statistics, thumbnails render after the whole batch is analyzed, with a progress line meanwhile. Changing film type or format re-analyzes every file and resets per-frame edits. The editor works from a 2560 px proxy of the selected file, loaded on demand; the grid uses the 1024 px analysis proxy.

- [ ] **Step 1: Write the app entry point**

**File:** `Sources/NegativeLab/NegativeLabApp.swift`
```swift
import SwiftUI

@main
struct NegativeLabApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("NegativeLab") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 960, minHeight: 620)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Scans…") { model.openPanel() }
                    .keyboardShortcut("o")
            }
        }
    }
}
```

- [ ] **Step 2: Write the model**

**File:** `Sources/NegativeLab/AppModel.swift`
```swift
import AppKit
import CoreImage
import NegativeLabCore
import SwiftUI

struct ScanSource: Identifiable {
    let id = UUID()
    let url: URL
    var proxy: CIImage?
    var frameRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var split: HalfSplit?
    var error: String?
}

struct FilmFrame: Identifiable {
    let id = UUID()
    let sourceID: UUID
    var halfIndex: Int?
    var geometry: FrameGeometry
    var adjustments = Adjustments()
    var stats: FrameStats?
    var analysis: FilmAnalysis?
    var thumbnail: CGImage?
    var needsReview = false
}

enum CropEdge: String, CaseIterable, Identifiable {
    case left = "Left", top = "Top", right = "Right", bottom = "Bottom"
    var id: String { rawValue }
}

/// Collects dropped file URLs from background callbacks.
private final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []

    func add(_ url: URL) {
        lock.lock()
        stored.append(url)
        lock.unlock()
    }

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var sources: [ScanSource] = []
    @Published var frames: [FilmFrame] = []
    @Published private(set) var filmType: FilmType = .colorNegative
    @Published private(set) var format: FrameFormat = .full
    @Published private(set) var rollConsistency = true
    @Published var selection: FilmFrame.ID?
    /// Non-nil while background work is running.
    @Published var status: String?
    @Published var exportErrors: [String] = []
    /// Bumped when the editor's high-resolution proxy changes.
    @Published private(set) var hiResVersion = 0

    private var hiRes: (sourceID: UUID, image: CIImage)?

    static let cropStep: CGFloat = 0.005
    static let minCrop: CGFloat = 0.05

    // MARK: - Lookup

    func frame(_ id: FilmFrame.ID) -> FilmFrame? { frames.first { $0.id == id } }
    func source(_ id: UUID) -> ScanSource? { sources.first { $0.id == id } }
    private func index(_ id: FilmFrame.ID) -> Int? { frames.firstIndex { $0.id == id } }

    func name(for frame: FilmFrame) -> String {
        guard let src = source(frame.sourceID) else { return "" }
        return Exporter.outputName(source: src.url, halfIndex: frame.halfIndex)
    }

    private func spec(for frame: FilmFrame) -> FrameSpec? {
        guard let analysis = frame.analysis else { return nil }
        return FrameSpec(geometry: frame.geometry, filmType: filmType, analysis: analysis, adjustments: frame.adjustments)
    }

    // MARK: - Adding files

    func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose scan files or a folder of scans"
        if panel.runModal() == .OK { add(urls: panel.urls) }
    }

    func handleDrop(_ providers: [NSItemProvider]) {
        let box = URLBox()
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { box.add(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            Task { @MainActor in self.add(urls: box.urls) }
        }
    }

    /// Files plus the supported files directly inside any folders, sorted by name.
    static func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                out += children.filter(RawLoader.isSupported)
            } else if RawLoader.isSupported(url) {
                out.append(url)
            }
        }
        return out.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func add(urls: [URL]) {
        let existing = Set(sources.map(\.url))
        let new = Self.expand(urls).filter { !existing.contains($0) }.map { ScanSource(url: $0) }
        guard !new.isEmpty else { return }
        sources.append(contentsOf: new)
        Task { await analyze(sourceIDs: new.map(\.id)) }
    }

    func removeAll() {
        sources = []
        frames = []
        selection = nil
        hiRes = nil
        exportErrors = []
    }

    // MARK: - Batch settings

    func setFilmType(_ value: FilmType) {
        guard value != filmType else { return }
        filmType = value
        reanalyzeAll()
    }

    func setFormat(_ value: FrameFormat) {
        guard value != format else { return }
        format = value
        reanalyzeAll()
    }

    func setRollConsistency(_ value: Bool) {
        guard value != rollConsistency else { return }
        rollConsistency = value
        Task { await updateAnalyses() }
    }

    private func reanalyzeAll() {
        selection = nil
        let ids = sources.map(\.id)
        Task { await analyze(sourceIDs: ids) }
    }

    // MARK: - Analysis

    private nonisolated static func analyzeJob(
        id: UUID, url: URL, format: FrameFormat, filmType: FilmType
    ) -> (UUID, Result<SourceAnalysis, Error>) {
        (id, Result { try Pipeline.analyze(url: url, format: format, filmType: filmType) })
    }

    private func analyze(sourceIDs: [UUID]) async {
        let wanted = Set(sourceIDs)
        let jobs = sources.filter { wanted.contains($0.id) }.map { ($0.id, $0.url) }
        guard !jobs.isEmpty else { return }
        let format = self.format
        let filmType = self.filmType
        var done = 0
        status = "Analyzing 0 of \(jobs.count)"

        await withTaskGroup(of: (UUID, Result<SourceAnalysis, Error>).self) { group in
            var next = 0
            while next < min(4, jobs.count) {
                let job = jobs[next]
                next += 1
                group.addTask { Self.analyzeJob(id: job.0, url: job.1, format: format, filmType: filmType) }
            }
            for await (id, result) in group {
                apply(id, result)
                done += 1
                status = "Analyzing \(done) of \(jobs.count)"
                if next < jobs.count {
                    let job = jobs[next]
                    next += 1
                    group.addTask { Self.analyzeJob(id: job.0, url: job.1, format: format, filmType: filmType) }
                }
            }
        }

        sortFrames()
        status = "Rendering previews"
        await updateAnalyses()
        status = nil
    }

    private func apply(_ id: UUID, _ result: Result<SourceAnalysis, Error>) {
        guard let si = sources.firstIndex(where: { $0.id == id }) else { return }
        frames.removeAll { $0.sourceID == id }
        switch result {
        case .success(let analysis):
            sources[si].proxy = analysis.proxy
            sources[si].frameRect = analysis.frameRect
            sources[si].split = analysis.split
            sources[si].error = nil
            for f in analysis.frames {
                frames.append(FilmFrame(
                    sourceID: id, halfIndex: f.halfIndex, geometry: FrameGeometry(crop: f.crop),
                    stats: f.stats, needsReview: f.needsReview
                ))
            }
        case .failure(let error):
            sources[si].proxy = nil
            sources[si].error = error.localizedDescription
        }
    }

    private func sortFrames() {
        let order = Dictionary(uniqueKeysWithValues: sources.enumerated().map { ($1.id, $0) })
        frames.sort {
            let a = order[$0.sourceID] ?? 0
            let b = order[$1.sourceID] ?? 0
            return a != b ? a < b : ($0.halfIndex ?? 0) < ($1.halfIndex ?? 0)
        }
    }

    /// Re-resolves black/white points for every frame and re-renders the thumbnails that changed.
    private func updateAnalyses() async {
        let indices = frames.indices.filter { frames[$0].stats != nil }
        let resolved = Pipeline.resolveAll(indices.map { frames[$0].stats! }, rollConsistency: rollConsistency)
        var changed: [FilmFrame.ID] = []
        for (k, i) in indices.enumerated() where frames[i].analysis != resolved[k] || frames[i].thumbnail == nil {
            frames[i].analysis = resolved[k]
            changed.append(frames[i].id)
        }
        for id in changed { await renderThumbnail(id) }
    }

    private func renderThumbnail(_ id: FilmFrame.ID) async {
        guard let f = frame(id), let spec = spec(for: f), let proxy = source(f.sourceID)?.proxy else { return }
        let cg = await Task.detached { Pipeline.renderCGImage(linear: proxy, spec: spec) }.value
        if let i = index(id) { frames[i].thumbnail = cg }
    }

    // MARK: - Editing

    /// Applies a change that does not affect statistics (adjustments, rotation, flips).
    func update(_ id: FilmFrame.ID, _ change: (inout FilmFrame) -> Void) {
        guard let i = index(id) else { return }
        change(&frames[i])
        Task { await renderThumbnail(id) }
    }

    func applyAdjustmentsToAll(from id: FilmFrame.ID) {
        guard let adjustments = frame(id)?.adjustments else { return }
        for i in frames.indices { frames[i].adjustments = adjustments }
        let ids = frames.map(\.id)
        Task { for id in ids { await renderThumbnail(id) } }
    }

    private func setCrop(_ id: FilmFrame.ID, _ crop: CGRect) {
        guard let i = index(id), let proxy = source(frames[i].sourceID)?.proxy else { return }
        frames[i].geometry.crop = crop
        frames[i].stats = Pipeline.stats(proxy: proxy, crop: crop, filmType: filmType)
        frames[i].needsReview = false
        Task {
            await updateAnalyses()
            await renderThumbnail(id)
        }
    }

    /// Moves one crop edge by a small step. Edges refer to the scan before rotation.
    func nudge(_ id: FilmFrame.ID, edge: CropEdge, inward: Bool) {
        guard let crop = frame(id)?.geometry.crop else { return }
        let step = inward ? Self.cropStep : -Self.cropStep
        var minX = crop.minX, minY = crop.minY, maxX = crop.maxX, maxY = crop.maxY
        switch edge {
        case .left: minX += step
        case .top: minY += step
        case .right: maxX -= step
        case .bottom: maxY -= step
        }
        minX = max(0, minX)
        minY = max(0, minY)
        maxX = min(1, maxX)
        maxY = min(1, maxY)
        guard maxX - minX >= Self.minCrop, maxY - minY >= Self.minCrop else { return }
        setCrop(id, CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
    }

    /// Moves the half-frame split of a scan and re-crops both halves.
    func setSplit(sourceID: UUID, position: CGFloat) {
        guard let si = sources.firstIndex(where: { $0.id == sourceID }), var split = sources[si].split else { return }
        split.position = position
        split.confident = true
        sources[si].split = split
        let rects = FrameDetector.halfRects(frame: sources[si].frameRect, split: split)
        for f in frames where f.sourceID == sourceID {
            guard let half = f.halfIndex, rects[half].width >= Self.minCrop, rects[half].height >= Self.minCrop else { continue }
            setCrop(f.id, rects[half])
        }
    }

    func select(offset: Int) {
        guard let id = selection, let i = index(id) else { return }
        let j = i + offset
        if frames.indices.contains(j) { selection = frames[j].id }
    }

    // MARK: - Editor preview

    func loadHiRes(for id: FilmFrame.ID) async {
        guard let f = frame(id), let src = source(f.sourceID), hiRes?.sourceID != src.id else { return }
        let url = src.url
        let sourceID = src.id
        let image = await Task.detached { () -> CIImage? in
            guard let loaded = try? RawLoader.load(url: url, maxLongEdge: 2560) else { return nil }
            return Renderer.shared.rasterize(loaded)
        }.value
        if let image {
            hiRes = (sourceID, image)
            hiResVersion += 1
        }
    }

    func editorImage(for id: FilmFrame.ID) async -> CGImage? {
        guard let f = frame(id), let spec = spec(for: f), let src = source(f.sourceID) else { return nil }
        let linear: CIImage
        if let hiRes, hiRes.sourceID == src.id {
            linear = hiRes.image
        } else if let proxy = src.proxy {
            linear = proxy
        } else {
            return nil
        }
        return await Task.detached { Pipeline.renderCGImage(linear: linear, spec: spec) }.value
    }

    // MARK: - Export

    private nonisolated static func exportJob(url: URL, spec: FrameSpec, destination: URL, options: ExportOptions) -> String? {
        do {
            try Pipeline.export(url: url, spec: spec, to: destination, options: options)
            return nil
        } catch {
            return "\(destination.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func exportAll(to directory: URL, options: ExportOptions) async {
        exportErrors = []
        var reserved = Set<URL>()
        var jobs: [(URL, FrameSpec, URL)] = []
        for f in frames {
            guard let spec = spec(for: f), let src = source(f.sourceID) else { continue }
            let destination = Exporter.uniqueURL(
                directory: directory, baseName: name(for: f), ext: options.format.fileExtension, reserved: reserved
            )
            reserved.insert(destination)
            jobs.append((src.url, spec, destination))
        }
        guard !jobs.isEmpty else { return }

        var done = 0
        var errors: [String] = []
        status = "Exporting 0 of \(jobs.count)"
        await withTaskGroup(of: String?.self) { group in
            var next = 0
            while next < min(2, jobs.count) {
                let job = jobs[next]
                next += 1
                group.addTask { Self.exportJob(url: job.0, spec: job.1, destination: job.2, options: options) }
            }
            for await failure in group {
                if let failure { errors.append(failure) }
                done += 1
                status = "Exporting \(done) of \(jobs.count)"
                if next < jobs.count {
                    let job = jobs[next]
                    next += 1
                    group.addTask { Self.exportJob(url: job.0, spec: job.1, destination: job.2, options: options) }
                }
            }
        }
        status = nil
        exportErrors = errors.sorted()
        if errors.isEmpty { NSWorkspace.shared.open(directory) }
    }
}
```

- [ ] **Step 3: Build is deferred**

`ContentView` does not exist yet, so the app target does not compile until Task 10. Verify the core still builds: `swift build --target NegativeLabCore` → `Build complete!`. Commit happens with Task 10.

---

### Task 10: Views

**Files:**
- Create: `Sources/NegativeLab/ContentView.swift`, `Sources/NegativeLab/EditorView.swift`, `Sources/NegativeLab/ExportSheet.swift`

**Interfaces:**
- Consumes: `AppModel` API from Task 9.
- Produces: `ContentView`, `EditorView(frameID:)`, `ExportSheet`.

- [ ] **Step 1: Write the main view (toolbar, drop zone, grid)**

**File:** `Sources/NegativeLab/ContentView.swift`
```swift
import NegativeLabCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var showExport = false
    @State private var dropTargeted = false

    var body: some View {
        Group {
            if model.sources.isEmpty {
                DropZoneView(targeted: dropTargeted)
            } else if let id = model.selection, model.frame(id) != nil {
                EditorView(frameID: id)
            } else {
                GridView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            model.handleDrop(providers)
            return true
        }
        .overlay(alignment: .bottom) {
            if let status = model.status {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(status)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 16)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Picker("Film", selection: Binding(get: { model.filmType }, set: { model.setFilmType($0) })) {
                    ForEach(FilmType.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .help("Film type for every scan in this batch")
                Picker("Format", selection: Binding(get: { model.format }, set: { model.setFormat($0) })) {
                    ForEach(FrameFormat.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .help("Half frame splits each scan into two pictures")
                Toggle("Match roll", isOn: Binding(get: { model.rollConsistency }, set: { model.setRollConsistency($0) }))
                    .toggleStyle(.checkbox)
                    .help("Share one color balance across all frames. Turn off when the batch mixes different rolls.")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Add Scans", systemImage: "plus") { model.openPanel() }
                Button("Clear", systemImage: "trash") { model.removeAll() }
                    .disabled(model.sources.isEmpty || model.status != nil)
                Button("Export All", systemImage: "square.and.arrow.up") { showExport = true }
                    .disabled(model.frames.isEmpty || model.status != nil)
            }
        }
        .sheet(isPresented: $showExport) { ExportSheet() }
        .alert("Some files were not exported", isPresented: Binding(
            get: { !model.exportErrors.isEmpty },
            set: { if !$0 { model.exportErrors = [] } }
        )) {
            Button("OK") { model.exportErrors = [] }
        } message: {
            Text(model.exportErrors.prefix(8).joined(separator: "\n"))
        }
    }
}

struct DropZoneView: View {
    @EnvironmentObject var model: AppModel
    let targeted: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "film")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(.secondary)
            Text("Drop negative scans here")
                .font(.title2)
            Text("RAW files or a folder. Pick film type and format in the toolbar.")
                .foregroundStyle(.secondary)
            Button("Choose Files…") { model.openPanel() }
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.4))
                .padding(24)
        }
    }
}

struct GridView: View {
    @EnvironmentObject var model: AppModel
    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 360), spacing: 16)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(model.frames) { frame in
                    FrameCell(frame: frame, name: model.name(for: frame))
                        .onTapGesture { model.selection = frame.id }
                }
                ForEach(model.sources.filter { $0.error != nil }) { source in
                    ErrorCell(name: source.url.lastPathComponent, message: source.error ?? "")
                }
            }
            .padding(16)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

struct FrameCell: View {
    let frame: FilmFrame
    let name: String

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumbnail = frame.thumbnail {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Rectangle()
                            .fill(.quaternary)
                            .overlay { ProgressView().controlSize(.small) }
                    }
                }
                .frame(height: 170)
                .frame(maxWidth: .infinity)
                if frame.needsReview {
                    Label("Check crop", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.yellow, in: Capsule())
                        .foregroundStyle(.black)
                        .padding(6)
                        .help("Automatic frame or split detection was unsure. Open to check.")
                }
            }
            Text(name)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}

struct ErrorCell: View {
    let name: String
    let message: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "xmark.octagon")
                .font(.title)
                .foregroundStyle(.red)
            Text(name).font(.caption).lineLimit(1).truncationMode(.middle)
            Text(message).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 200)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }
}
```

- [ ] **Step 2: Write the editor**

**File:** `Sources/NegativeLab/EditorView.swift`
```swift
import NegativeLabCore
import SwiftUI

/// Everything that changes what the editor preview looks like.
private struct PreviewKey: Equatable {
    var id: FilmFrame.ID
    var geometry: FrameGeometry
    var adjustments: Adjustments
    var analysis: FilmAnalysis?
    var filmType: FilmType
    var hiResVersion: Int
}

struct EditorView: View {
    @EnvironmentObject var model: AppModel
    let frameID: FilmFrame.ID
    @State private var preview: CGImage?

    var body: some View {
        if let frame = model.frame(frameID) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    header(frame)
                    Divider()
                    ZStack {
                        Color(nsColor: .underPageBackgroundColor)
                        if let image = preview ?? frame.thumbnail {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .padding(20)
                        } else {
                            ProgressView()
                        }
                    }
                }
                Divider()
                Inspector(frame: frame)
                    .frame(width: 290)
            }
            .task(id: frame.sourceID) {
                await model.loadHiRes(for: frameID)
            }
            .task(id: PreviewKey(
                id: frame.id, geometry: frame.geometry, adjustments: frame.adjustments,
                analysis: frame.analysis, filmType: model.filmType, hiResVersion: model.hiResVersion
            )) {
                if let image = await model.editorImage(for: frameID), !Task.isCancelled {
                    preview = image
                }
            }
            .onChange(of: frameID) { preview = nil }
        }
    }

    private func header(_ frame: FilmFrame) -> some View {
        HStack {
            Button("Grid", systemImage: "square.grid.2x2") { model.selection = nil }
                .keyboardShortcut(.escape, modifiers: [])
            Spacer()
            Text(model.name(for: frame)).font(.headline)
            Spacer()
            Button("Previous", systemImage: "chevron.left") { model.select(offset: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .labelStyle(.iconOnly)
            Button("Next", systemImage: "chevron.right") { model.select(offset: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .labelStyle(.iconOnly)
        }
        .padding(10)
    }
}

private struct Inspector: View {
    @EnvironmentObject var model: AppModel
    let frame: FilmFrame

    private func adjustment(_ keyPath: WritableKeyPath<Adjustments, Float>) -> Binding<Float> {
        Binding(
            get: { frame.adjustments[keyPath: keyPath] },
            set: { value in model.update(frame.id) { $0.adjustments[keyPath: keyPath] = value } }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section("Tone & Color") {
                    slider("Exposure", adjustment(\.exposure), -2...2)
                    slider("Contrast", adjustment(\.contrast), -1...1)
                    slider("Warmth", adjustment(\.warmth), -1...1)
                    slider("Tint", adjustment(\.tint), -1...1)
                    HStack {
                        Button("Reset") { model.update(frame.id) { $0.adjustments = Adjustments() } }
                            .disabled(frame.adjustments == Adjustments())
                        Spacer()
                        Button("Apply to All") { model.applyAdjustmentsToAll(from: frame.id) }
                            .help("Copy these tone and color settings to every frame")
                    }
                }

                section("Orientation") {
                    HStack {
                        Button("Rotate Left", systemImage: "rotate.left") {
                            model.update(frame.id) { $0.geometry.quarterTurns = ($0.geometry.quarterTurns + 3) % 4 }
                        }
                        Button("Rotate Right", systemImage: "rotate.right") {
                            model.update(frame.id) { $0.geometry.quarterTurns = ($0.geometry.quarterTurns + 1) % 4 }
                        }
                        Button("Flip Horizontal", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                            model.update(frame.id) { $0.geometry.flipH.toggle() }
                        }
                        Button("Flip Vertical", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
                            model.update(frame.id) { $0.geometry.flipV.toggle() }
                        }
                    }
                    .labelStyle(.iconOnly)
                }

                section("Crop") {
                    Text("Edges of the scan before rotation.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(CropEdge.allCases) { edge in
                        HStack {
                            Text(edge.rawValue)
                            Spacer()
                            Button("Crop less", systemImage: "minus") { model.nudge(frame.id, edge: edge, inward: false) }
                            Button("Crop more", systemImage: "plus") { model.nudge(frame.id, edge: edge, inward: true) }
                        }
                        .labelStyle(.iconOnly)
                    }
                }

                if frame.halfIndex != nil, let source = model.source(frame.sourceID), let split = source.split {
                    section("Half-Frame Split") {
                        let lower = split.horizontal ? source.frameRect.minX : source.frameRect.minY
                        let upper = split.horizontal ? source.frameRect.maxX : source.frameRect.maxY
                        let span = upper - lower
                        Slider(
                            value: Binding(
                                get: { split.position },
                                set: { model.setSplit(sourceID: source.id, position: $0) }
                            ),
                            in: (lower + span * 0.3)...(lower + span * 0.7)
                        )
                        Text("Moves the dividing line between the two pictures.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
    }

    private func slider(_ label: String, _ value: Binding<Float>, _ range: ClosedRange<Float>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(value.wrappedValue, format: .number.precision(.fractionLength(2)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }
}
```

- [ ] **Step 3: Write the export sheet**

**File:** `Sources/NegativeLab/ExportSheet.swift`
```swift
import AppKit
import NegativeLabCore
import SwiftUI

struct ExportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var format: ExportFormat = .tiff16
    @State private var quality = 0.95

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export \(model.frames.count) \(model.frames.count == 1 ? "image" : "images")")
                .font(.title3.bold())
            Picker("Format", selection: $format) {
                ForEach(ExportFormat.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.radioGroup)
            if format == .jpeg {
                HStack {
                    Text("Quality")
                    Slider(value: $quality, in: 0.6...1)
                    Text(quality, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
            Text("Full resolution. Existing files are never overwritten.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Choose Folder & Export") { chooseFolder() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        let options = ExportOptions(format: format, jpegQuality: quality)
        dismiss()
        Task { await model.exportAll(to: directory, options: options) }
    }
}
```

- [ ] **Step 4: Build everything and run all tests**

Run: `swift build && swift test`
Expected: `Build complete!` with no errors; all tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/NegativeLab
git commit -m "feat: add SwiftUI app with grid, editor and export"
```

---

### Task 11: App bundle and launch check

**Files:**
- Create: `scripts/build-app.sh`, `scripts/Info.plist`
- Modify: `.gitignore` (add `dist/`)

**Interfaces:**
- Produces: `dist/NegativeLab.app`.

- [ ] **Step 1: Write the Info.plist**

**File:** `scripts/Info.plist`
```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>NegativeLab</string>
    <key>CFBundleDisplayName</key>
    <string>NegativeLab</string>
    <key>CFBundleIdentifier</key>
    <string>local.negativelab.app</string>
    <key>CFBundleExecutable</key>
    <string>NegativeLab</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.photography</string>
</dict>
</plist>
```

- [ ] **Step 2: Write the bundle script**

**File:** `scripts/build-app.sh`
```bash
#!/bin/bash
# Builds a release binary and wraps it as dist/NegativeLab.app.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/NegativeLab"

APP="dist/NegativeLab.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/NegativeLab"
cp scripts/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"
```

- [ ] **Step 3: Build the app**

Run: `chmod +x scripts/build-app.sh && echo "dist/" >> .gitignore && ./scripts/build-app.sh`
Expected: ends with `Built dist/NegativeLab.app`.

- [ ] **Step 4: Launch check**

Run: `open dist/NegativeLab.app && sleep 4 && pgrep -x NegativeLab`
Expected: a process id is printed (the app is running and showing the drop zone). Quit with `pkill -x NegativeLab`.

- [ ] **Step 5: Real-scan check (needs sample RAWs in `samples/`)**

Drop the sample scans on the window. Check: frames are cropped to the picture; color negatives come out without an orange or cyan cast; half-frame scans split into two; B&W is neutral; Export All writes files that open in Preview. Record what is off (crop, cast, contrast) — the tuning constants live in `FrameDetector` (thresholds), `FilmAnalyzer` (percentiles, `minRange`) and `ToneMapper` (`baseContrast`, `displayGamma`).

- [ ] **Step 6: Commit**

```bash
git add scripts .gitignore
git commit -m "build: add app bundle script"
```

---

## Self-review notes

- Spec coverage: RAW decode (Task 5), frame detection + half-frame split (Task 4), film analysis/inversion/range (Tasks 2, 3, 6), roll consistency (Tasks 2, 8), output formats/naming/metadata/no-overwrite (Task 7), modules (all), performance proxies + bounded export concurrency (Tasks 8, 9), error tiles + review flags + per-file export errors (Tasks 9, 10), tests (Tasks 2–8), app flow (Tasks 9–11). Slides, presets, dust removal and sessions are Plan 2.
- Deviations from the spec, all intentional: the half-frame split is adjusted with a slider rather than by dragging a line on the image; crop is nudged with per-edge buttons; previews appear after the whole batch is analyzed (roll balance needs every frame) rather than one by one; TIFF/JPEG/PNG scans are also accepted because the loader falls back to them for free.
- Changes made during execution, after checking a converted synthetic negative by eye:
  - Film base is measured from the rebate (or half-frame gap) when visible and used as the shadow color reference (`FrameDetection.base`, `FrameStats.base`, `FilmAnalyzer.baseDensity`). Per-channel black points taken from picture content alone gave strong casts on scenes without neutral shadows.
  - `FilmAnalyzer.resolve` places black/white levels so no channel clips beyond its percentiles.
  - `ToneMapper` converts normalized density to scene-linear light (film gamma 0.6) before the display curve; exposure is in true stops. Mapping density straight to display brightness was washed out.
  - The app uses a single `Window` scene with an `AppDelegate`, and `Info.plist` declares document types, so scans can be opened from Finder or dropped on the Dock icon.
  - The code blocks above for `FilmAnalyzer`, `FrameDetector`, `ToneMapper`, `Pipeline`, `NegativeLabApp` and their tests predate these changes; the repository is the source of truth.
