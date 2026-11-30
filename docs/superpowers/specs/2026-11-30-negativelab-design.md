# NegativeLab — Design

Date: 2026-11-30

## Purpose

A native macOS app (Apple Silicon) that converts camera-scanned film negatives (RAW files) into high-quality positives, automatically, in batches. Supports color negative (C-41), black-and-white, and slide (E-6 positive) film, and full-frame or half-frame 35mm scans. Includes automatic dust removal, film stock presets, and auto-saved sessions. Half-frame scans (two images in one 35mm frame) are split into individual images.

## Platform and stack

- macOS 15+, Apple Silicon.
- Swift 6, SwiftUI for UI.
- Core Image with a Metal-backed `CIContext` for all pixel work; working format 32-bit float (RGBAf / RGBAh), linear, wide-gamut working space (linear Rec. 2020).
- RAW decoding through `CIRAWFilter` (Apple RAW engine). Supported cameras are those macOS supports.
- Swift Package for the core library (`NegativeLabCore`) plus an app target. Delivered as a double-clickable `NegativeLab.app`.
- No third-party dependencies.

## User flow

1. Drop RAW files or a folder on the window, or use Open.
2. Choose batch settings: film type (`Color negative` / `B&W negative` / `Slide`), format (`Full frame` / `Half frame`), film stock preset (default `Neutral`), dust removal (`Off` / `Low` / `Medium` / `High`, default `Off`).
3. All frames convert automatically in the background; results appear in a preview grid as they finish.
4. Clicking a frame opens a detail editor with light fixes:
   - exposure, contrast, warm/cool, tint
   - rotate 90° left/right, flip horizontal/vertical
   - crop nudge (adjust the detected frame rectangle)
   - half-frame split line (draggable)
   - film stock preset and dust removal strength (per-frame override of the batch setting)
   - "Apply to all" copies tone/color adjustments, preset, and dust strength (not crop or split) to every frame.
5. Export All: choose format (16-bit TIFF or JPEG), quality (JPEG), and output folder.

Originals are never modified. Adjustments are auto-saved to a session file (see Sessions).

## Conversion pipeline

Per source file, in linear float:

1. **RAW decode** — `CIRAWFilter` with: linear output (no tone curve / boost 0), no sharpening, no noise reduction, gamut mapping off, fixed neutral white balance so all frames in a batch decode identically.
2. **Frame detection** — find the rectangle containing film image, excluding the holder and rebate. Method: downsample, compute row/column mean-density profiles, find the edges where the holder (dark, or clear light source) transitions to film. Result is an axis-aligned rectangle with a small inset. Fallback: full image with a 2% inset.
3. **Half-frame split** (half-frame mode only) — compute the density profile along the long axis inside the detected rectangle; the inter-frame gap is the unexposed (film-base-bright) band nearest the center, searched within the middle 30%. Split at the gap center, trimming the gap width. Fallback: exact center. Produces two output images, ordered left-to-right (top-to-bottom if the scan is portrait), named with `_a` / `_b` suffixes.
4. **Film base estimate** — per-channel value of unexposed film (orange mask for color). Taken from rebate/gap pixels when detected; otherwise the per-channel 99.9th percentile inside the frame. Each channel is divided by its base value, normalizing film base to white.
5. **Density inversion** — per channel: `d = -log10(max(t, ε))`, where `t` is base-normalized transmittance. Density is proportional to scene log-exposure, so this is the positive in log space.
6. **Per-channel range** — per-channel black and white points from density histogram percentiles (0.1% and 99.9%), mapped to 0–1. This neutralizes residual color cast and sets dynamic range. For B&W, channels are first collapsed to a single luminance channel and one range is used.
7. **Tone and encode** — apply a mild filmic S-curve and print gamma, then user adjustments (exposure, contrast, warm/cool, tint), then convert to the output color space.

**Slide mode** — steps 4–6 are replaced: no film base division and no inversion. The linear image gets a per-channel white/black point from histogram percentiles (0.1% / 99.9%), with the channel white points pulled only partway toward neutral (50%) so the slide's own color rendering is kept while light-source cast is reduced. Step 7 applies unchanged, with a gentler default curve since slides already carry print contrast.

**Roll consistency** (default on): the color balance (per-channel offsets of the black and white points, taken as the median across all frames in the batch) is shared, so frames from one roll match and a frame dominated by one color is not mis-balanced. Each frame still sets its own overall exposure range. When off, each frame is analyzed independently.

## Dust removal

Camera scans have no infrared channel, so detection is image-based:

1. On the converted positive (luminance), compute the difference from a small median-filtered copy (radius scaled to resolution).
2. Flag pixels that deviate strongly in the dust direction — brighter than surroundings for negatives (dust blocks light, so it inverts to white), darker for slides — and that form small, compact blobs (area and aspect limits). Thin long shapes within a length limit are kept as hair/scratch candidates.
3. Dilate the mask slightly and fill flagged pixels from the median-filtered image, feathered at the mask edge.

Strength (`Low` / `Medium` / `High`) sets the deviation threshold and maximum blob size. It is off by default because image-based detection can remove real detail such as specular highlights, stars, or catchlights. The detail editor has a "show dust mask" toggle so the user can see what will be removed. Detection runs at full resolution at export and at proxy resolution for preview.

## Film stock presets

A preset is a small set of rendering parameters applied in step 7: tone-curve shape (toe, shoulder, contrast), saturation, per-channel gamma offsets (shadow/highlight color bias), and for B&W a channel-mix weighting. Presets are hand-tuned looks named for the stock they approximate; they are not measured profiles.

- Color negative: Neutral, Portra 160, Portra 400, Ektar 100, Gold 200, Ultramax 400, Fuji 400H, Superia 400, CineStill 800T.
- B&W: Neutral, Tri-X 400, HP5 Plus, T-Max 100, Delta 3200.
- Slide: Neutral, Velvia 50, Provia 100F, Ektachrome E100.

Presets are data (a bundled JSON file), so adding or tuning one needs no code change. The preset does not change inversion or balance; it only shapes the final rendering, and user adjustments apply on top.

## Sessions

Opening a batch creates a session, auto-saved as JSON to `~/Library/Application Support/NegativeLab/Sessions/`. It stores source file paths (as security-scoped bookmarks), batch settings, and per-frame adjustments (tone/color, crop, split, rotation, preset, dust strength). Pixel data is not stored; previews are regenerated on reopen. A "Recent Sessions" list on the start screen reopens one. Missing source files show as error tiles. Sessions can be deleted from the list.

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
| `DustRemover` | Dust mask detection and fill on a positive image | Core Image kernels |
| `FilmPresets` | Load preset definitions; preset → rendering parameters | bundled JSON |
| `SessionStore` | Save/load/list/delete session JSON | Foundation |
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
- Unit tests for slide mode (synthetic positive with a color cast is neutralized partway, not inverted).
- Unit tests for dust removal: synthetic image with injected specks — specks removed, a larger bright feature preserved.
- Unit tests for preset loading and session round-trip (save → load equals original).
- Manual verification against real sample RAWs placed in `samples/` (git-ignored).

## Out of scope (v1)

Lightroom integration, manual dust spotting/healing brush, user-created presets in the UI, measured film profiles, non-35mm formats, scanner TIFF input, code signing/notarization for distribution.

## Build order

1. Core conversion: RAW load, frame detection, color/B&W inversion, export. Usable app at this point.
2. Half-frame split, detail editor, roll consistency.
3. Slide mode and film stock presets.
4. Dust removal.
5. Sessions.

## As built (differences from the text above)

- **Film base**: measured from the rebate or half-frame gap when one is visible and used as the shadow color reference; picture percentiles are the fallback. Tone mapping converts density to scene-linear light (film gamma 0.6) before the display curve.
- **Dust removal**: uses morphological opening/closing (Core Image built-ins) instead of a median filter. The radius limits the size of what is removed; there is no separate blob-shape test.
- **Presets**: definitions are JSON embedded in `FilmPresets.swift` rather than a separate bundled file (a hand-assembled `.app` cannot use SwiftPM resource bundles cleanly). B&W presets change contrast and fade only; there is no channel mix.
- **Sessions**: store plain file paths. The app is not sandboxed, so security-scoped bookmarks are unnecessary.
- **Editor**: half-frame split is a slider and crop is nudged per edge with buttons, not dragged on the image.
- **Grid**: previews appear after the whole batch is analyzed, because roll balance needs every frame.
- **Input**: TIFF, JPEG and PNG scans are also accepted. Scans can be opened from Finder ("Open With") or dropped on the Dock icon.
- **Not yet verified**: decoding of real camera RAW files and conversion quality on real film. All checks so far used synthetic negatives.
