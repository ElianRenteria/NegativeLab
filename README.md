<p align="center"><img src="docs/icon.png" width="128" alt="NegativeLab icon"></p>

# NegativeLab

A macOS app that turns camera-scanned film negatives into positives. Drop a roll of RAW files on the window and every frame is cropped, inverted and color-balanced automatically; open a frame only when the automatic result needs a fix.

> **Status: early.** The conversion has been checked against synthetic negatives and unit tests, not yet against a wide range of real film and cameras. Expect to tune it. Reports with sample scans are welcome.

## Features

- **Film types**: color negative (C-41), black-and-white negative, and slide film.
- **Automatic conversion**: finds the picture inside the film holder, measures the film base from the rebate, inverts in density space, and balances color across the whole roll.
- **Half frame**: splits a 35mm scan that holds two half-frame pictures into two images.
- **Fixes when you need them**: exposure, contrast, warmth, tint, a neutral picker, rotate and flip, crop and split adjustment on the image, per-frame film look and dust removal, undo and redo.
- **Inspect**: pinch to zoom up to 200%, pan, and compare the edited result with the automatic result or the original scan.
- **Film stock looks**: 15 hand-tuned presets (approximations, not measured profiles).
- **Dust removal**: image-based, off by default, with a view of exactly what it will change.
- **Export**: 16-bit TIFF (Adobe RGB) or JPEG (sRGB) at full resolution. Capture metadata is kept and existing files are never overwritten.
- **Sessions**: every batch is saved automatically and can be reopened. Original scans are never modified.

## Requirements

- macOS 15 or later on Apple Silicon
- Xcode 16 or later (Swift 6 toolchain) to build
- A camera whose RAW format macOS can read. 16-bit TIFF scans work too.

## Build and run

```sh
git clone https://github.com/ElianRenteria/NegativeLab.git
cd NegativeLab
./scripts/build-app.sh            # builds dist/NegativeLab.app
./scripts/build-app.sh --install  # builds and copies it to /Applications
```

The app is signed ad hoc, for the Mac it was built on. There are no third-party dependencies.

Run the tests with `swift test`.

## Using it

1. Drop RAW files or a folder on the window, or on the Dock icon.
2. Set the film type and format (full frame or half frame) in the sidebar.
3. Wait for the grid. Frames where detection was unsure are marked "Check crop".
4. Click a frame to open the editor. Useful keys:

   | Key | Action |
   |---|---|
   | Pinch, double-click, `Z` | Zoom |
   | `\` | Flip between edited and automatic result |
   | `X` | Reject or restore the frame (rejected frames are not exported) |
   | `←` `→` | Previous / next frame |
   | `⌘[` `⌘]` | Rotate |
   | `⌘Z` `⇧⌘Z` | Undo / redo |
   | `Esc` | Back to the grid |

5. Click **Export**.

For the best automatic results, scan with a little of the unexposed film edge visible around each frame: the app uses it to measure the film base color.

## How the conversion works

1. The RAW file is decoded to linear light with no tone curve, sharpening or noise reduction, and a fixed white balance.
2. The dark holder and the bright film rebate are trimmed to find the picture.
3. Each channel is converted to density (`-log10` of transmittance). The film base sets the shadow color; density percentiles set the black and white points per channel, which removes the orange mask.
4. With "Match roll" on, the color balance is shared across all frames, so one frame dominated by a single color is not mis-balanced.
5. Normalized density is converted to scene-linear light, then a display curve and the chosen look are applied.

All of this is baked into a per-channel lookup table and applied on the GPU with Core Image. The details are in [`docs/superpowers/specs`](docs/superpowers/specs).

## Project layout

| Path | Contents |
|---|---|
| `Sources/NegativeLabCore` | Detection, analysis, conversion, export. No UI. |
| `Sources/NegativeLab` | The SwiftUI app. |
| `Tests/NegativeLabCoreTests` | Unit and end-to-end tests using synthetic scans. |
| `scripts` | App bundle script, icon generator, `Info.plist`. |

## License

[MIT](LICENSE)
