# NegativeLab — Design

Date: 2026-11-30

## Purpose

A native macOS app (Apple Silicon) that converts camera-scanned film negatives (RAW files) into high-quality positives, automatically, in batches. Supports color negative (C-41) and black-and-white film, and full-frame or half-frame 35mm scans. Half-frame scans (two images in one 35mm frame) are split into individual images.

## Platform and stack

- macOS 15+, Apple Silicon.
- Swift 6, SwiftUI for UI.
- Core Image with a Metal-backed `CIContext` for all pixel work; working format 32-bit float (RGBAf / RGBAh), linear, wide-gamut working space (linear Rec. 2020).
- RAW decoding through `CIRAWFilter` (Apple RAW engine). Supported cameras are those macOS supports.
- Swift Package for the core library (`NegativeLabCore`) plus an app target. Delivered as a double-clickable `NegativeLab.app`.
- No third-party dependencies.

## User flow

1. Drop RAW files or a folder on the window, or use Open.
2. Choose batch settings: film type (`Color` / `B&W`), format (`Full frame` / `Half frame`).
3. All frames convert automatically in the background; results appear in a preview grid as they finish.
4. Clicking a frame opens a detail editor with light fixes:
   - exposure, contrast, warm/cool, tint
   - rotate 90° left/right, flip horizontal/vertical
   - crop nudge (adjust the detected frame rectangle)
   - half-frame split line (draggable)
   - "Apply to all" copies tone/color adjustments (not crop or split) to every frame.
5. Export All: choose format (16-bit TIFF or JPEG), quality (JPEG), and output folder.

Originals are never modified. Adjustments live in memory for the session; there is no catalog or saved session.

## Conversion pipeline

Per source file, in linear float:

1. **RAW decode** — `CIRAWFilter` with: linear output (no tone curve / boost 0), no sharpening, no noise reduction, gamut mapping off, fixed neutral white balance so all frames in a batch decode identically.
2. **Frame detection** — find the rectangle containing film image, excluding the holder and rebate. Method: downsample, compute row/column mean-density profiles, find the edges where the holder (dark, or clear light source) transitions to film. Result is an axis-aligned rectangle with a small inset. Fallback: full image with a 2% inset.
3. **Half-frame split** (half-frame mode only) — compute the density profile along the long axis inside the detected rectangle; the inter-frame gap is the unexposed (film-base-bright) band nearest the center, searched within the middle 30%. Split at the gap center, trimming the gap width. Fallback: exact center. Produces two output images, ordered left-to-right (top-to-bottom if the scan is portrait), named with `_a` / `_b` suffixes.
4. **Film base estimate** — per-channel value of unexposed film (orange mask for color). Taken from rebate/gap pixels when detected; otherwise the per-channel 99.9th percentile inside the frame. Each channel is divided by its base value, normalizing film base to white.
5. **Density inversion** — per channel: `d = -log10(max(t, ε))`, where `t` is base-normalized transmittance. Density is proportional to scene log-exposure, so this is the positive in log space.
6. **Per-channel range** — per-channel black and white points from density histogram percentiles (0.1% and 99.9%), mapped to 0–1. This neutralizes residual color cast and sets dynamic range. For B&W, channels are first collapsed to a single luminance channel and one range is used.
7. **Tone and encode** — apply a mild filmic S-curve and print gamma, then user adjustments (exposure, contrast, warm/cool, tint), then convert to the output color space.

**Roll consistency** (default on): film base and per-channel range are computed from statistics pooled across all frames in the batch, so frames from one roll match. When off, each frame is analyzed independently.

## Output

- **TIFF**: 16-bit, Adobe RGB (1998), uncompressed or LZW.
- **JPEG**: 8-bit, sRGB, quality slider (default 95).
- Full source resolution (after crop). EXIF capture metadata carried over from the RAW; orientation baked in.
- File naming: `<source name>.tif|jpg`, with `_a`/`_b` for half-frame halves. Existing files are not overwritten; a numeric suffix is appended.

## Modules

| Module | Responsibility | Depends on |
|---|---|---|
| `RawLoader` | File URL → linear `CIImage` + metadata | Core Image |
| `FrameDetector` | Frame rectangle; half-frame split position | downsampled pixel buffer only |
| `FilmAnalysis` | Film base and per-channel density range from one frame or pooled frames | pixel statistics |
| `NegativeConverter` | Pure function: (linear image, analysis, params) → positive `CIImage` | Core Image kernels |
| `BatchEngine` | Concurrency, preview cache, progress, per-frame state | all of the above |
| `Exporter` | Render at full resolution and write TIFF/JPEG | ImageIO |
| App UI | Drop target, grid, detail editor, export sheet | `BatchEngine` |

`FrameDetector`, `FilmAnalysis`, and the conversion math operate on plain numeric buffers or parameters so they are unit-testable without RAW files.

## Performance

- Analysis and previews run on downsampled proxies (long edge ~2048 px).
- Full-resolution rendering only at export, with bounded concurrency to cap memory.
- Target: a 36-frame roll previews in well under a minute on an M4.

## Error handling

- Unsupported or unreadable file: frame shows an error tile with the reason; the rest of the batch continues.
- Frame detection or split failure: falls back as described above and marks the frame so the user can check it.
- Export failure (disk full, permissions): reported per file; remaining files continue.

## Testing

- Unit tests with synthetic negatives: build a known positive, simulate a negative with an orange mask, and assert the converter recovers it within tolerance.
- Unit tests for frame detection and half-frame split on synthetic density profiles, including fallback cases.
- Manual verification against real sample RAWs placed in `samples/` (git-ignored).

## Out of scope (v1)

Slide film, dust/scratch removal, film stock presets, Lightroom integration, saved sessions/catalog, non-35mm formats, scanner TIFF input, code signing/notarization for distribution.
