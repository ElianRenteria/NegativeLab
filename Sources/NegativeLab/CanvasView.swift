import AppKit
import NegativeLabCore
import SwiftUI

enum CanvasTool: Equatable {
    /// Look at the picture: zoom and pan.
    case view
    /// Next click sets white balance from the clicked point.
    case pickNeutral
    /// Show the whole scan with a draggable crop box (and split line for half frames).
    case crop
}

/// Where the image sits in the canvas for a zoom level and center point.
struct CanvasLayout: Equatable {
    static let padding: CGFloat = 24

    let container: CGSize
    /// Image size in points at zoom 1 (fits the canvas with padding).
    let fitted: CGSize
    let zoom: CGFloat
    /// Unit point of the image at the middle of the canvas, kept inside the image.
    let center: CGPoint

    init(container: CGSize, imageSize: CGSize, zoom: CGFloat, center: CGPoint) {
        self.container = container
        let available = CGSize(width: max(1, container.width - Self.padding * 2), height: max(1, container.height - Self.padding * 2))
        let s = min(available.width / max(1, imageSize.width), available.height / max(1, imageSize.height))
        fitted = CGSize(width: max(1, imageSize.width * s), height: max(1, imageSize.height * s))
        self.zoom = zoom
        let visible = CGSize(width: min(1, container.width / (fitted.width * zoom)), height: min(1, container.height / (fitted.height * zoom)))
        self.center = CGPoint(
            x: min(max(center.x, visible.width / 2), 1 - visible.width / 2),
            y: min(max(center.y, visible.height / 2), 1 - visible.height / 2)
        )
    }

    var scaled: CGSize { CGSize(width: fitted.width * zoom, height: fitted.height * zoom) }

    /// Visible part of the image (unit rect, top-left origin).
    var viewport: CGRect {
        let w = min(1, container.width / scaled.width)
        let h = min(1, container.height / scaled.height)
        return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
    }

    func viewPoint(_ unit: CGPoint) -> CGPoint {
        CGPoint(x: container.width / 2 + (unit.x - center.x) * scaled.width,
                y: container.height / 2 + (unit.y - center.y) * scaled.height)
    }

    func unitPoint(_ view: CGPoint) -> CGPoint {
        CGPoint(x: center.x + (view.x - container.width / 2) / scaled.width,
                y: center.y + (view.y - container.height / 2) / scaled.height)
    }

    func viewRect(_ unit: CGRect) -> CGRect {
        let a = viewPoint(unit.origin)
        return CGRect(x: a.x, y: a.y, width: unit.width * scaled.width, height: unit.height * scaled.height)
    }
}

/// Forwards trackpad and scroll-wheel events (scroll, pinch, two-finger double-tap) to
/// whatever handler the canvas currently has. AppKit events are used directly because
/// they are delivered reliably regardless of which SwiftUI gesture is active.
private final class ScrollMonitor: ObservableObject {
    /// Returns true when it used the event.
    var handler: ((NSEvent) -> Bool)?
    /// Pointer position in the canvas, nil when outside it. Not published: read on events only.
    var pointer: CGPoint?
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify]) { [weak self] event in
            self?.handler?(event) == true ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { stop() }
}

private struct Rendered {
    var image: CGImage
    var viewport: CGRect
    var wholeScan: Bool
    var frameID: FilmFrame.ID
}

private struct RenderKey: Equatable {
    var id: FilmFrame.ID
    var geometry: FrameGeometry
    var adjustments: Adjustments
    var analysis: FilmAnalysis?
    var filmType: FilmType
    var hiResVersion: Int
    var presetID: String
    var batchPresetID: String
    var dust: DustStrength
    var showDustMask: Bool
    var compare: CompareMode
    var wholeScan: Bool
    var viewport: CGRect
    var pixels: CGSize
}

private struct CropDrag {
    enum Target { case edges(left: Bool, right: Bool, top: Bool, bottom: Bool), move, split }
    var target: Target
    var startRect: CGRect
    var startSplit: CGFloat
}

struct CanvasView: View {
    @EnvironmentObject var model: AppModel
    let frame: FilmFrame
    let compare: CompareMode
    @Binding var tool: CanvasTool
    /// 1 = whole picture fits the canvas.
    @Binding var zoom: CGFloat
    @Binding var center: CGPoint
    /// Zoom value at which one image pixel is one screen pixel; reported to the editor.
    @Binding var zoomAt100: CGFloat

    @State private var rendered: Rendered?
    @State private var panStart: CGPoint?
    @State private var cropDrag: CropDrag?
    @State private var draftCrop: CGRect?
    @State private var draftSplit: CGFloat?
    @StateObject private var scroll = ScrollMonitor()

    private var wholeScan: Bool { tool == .crop }
    private var source: ScanSource? { model.source(frame.sourceID) }
    private var backingScale: CGFloat { NSScreen.main?.backingScaleFactor ?? 2 }

    private func layout(in size: CGSize) -> CanvasLayout {
        let imageSize = wholeScan ? (source?.nativeSize ?? CGSize(width: 3, height: 2)) : model.outputPixelSize(frame)
        return CanvasLayout(container: size, imageSize: imageSize,
                            zoom: wholeScan ? 1 : zoom, center: wholeScan ? CGPoint(x: 0.5, y: 0.5) : center)
    }

    private func zoomFor100(_ layout: CanvasLayout) -> CGFloat {
        max(1, model.outputPixelSize(frame).width / (layout.fitted.width * backingScale))
    }

    private func clampZoom(_ z: CGFloat, _ layout: CanvasLayout) -> CGFloat {
        min(max(z, 1), max(1, zoomFor100(layout) * 2))
    }

    var body: some View {
        GeometryReader { geo in
            let layout = layout(in: geo.size)
            let _ = scroll.handler = { event in handleScroll(event, layout) }
            ZStack(alignment: .top) {
                Theme.canvas
                imageLayer(layout)
                if tool == .crop { cropOverlay(layout) }
                if let hint { hintLabel(hint) }
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(dragGesture(layout))
            .simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { value in
                    guard tool == .view else { return }
                    toggleZoom(at: value.location, layout)
                }
            )
            .simultaneousGesture(
                SpatialTapGesture(count: 1).onEnded { value in
                    guard tool == .pickNeutral else { return }
                    let p = layout.unitPoint(value.location)
                    if (0...1).contains(p.x), (0...1).contains(p.y) {
                        model.pickNeutral(frame.id, at: p)
                        tool = .view
                    }
                }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): scroll.pointer = point
                case .ended: scroll.pointer = nil
                }
            }
            .onChange(of: zoomFor100(layout), initial: true) { _, value in zoomAt100 = value }
            .task(id: renderKey(layout)) { await render(layout) }
        }
        .onAppear { scroll.start() }
        .onDisappear { scroll.stop() }
    }

    // MARK: - Image

    @ViewBuilder
    private func imageLayer(_ layout: CanvasLayout) -> some View {
        if let r = rendered, r.frameID == frame.id, r.wholeScan == wholeScan {
            // Placed by its own viewport, so it tracks pans and zooms until a sharper render lands.
            let rect = layout.viewRect(r.viewport)
            Image(decorative: r.image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: max(1, rect.width), height: max(1, rect.height))
                .shadow(color: .black.opacity(0.5), radius: 14, y: 4)
                .position(x: rect.midX, y: rect.midY)
        } else if !wholeScan, let thumbnail = frame.thumbnail {
            let rect = layout.viewRect(CGRect(x: 0, y: 0, width: 1, height: 1))
            Image(decorative: thumbnail, scale: 1)
                .resizable()
                .frame(width: max(1, rect.width), height: max(1, rect.height))
                .position(x: rect.midX, y: rect.midY)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func renderKey(_ layout: CanvasLayout) -> RenderKey {
        let v = layout.viewport
        return RenderKey(
            id: frame.id, geometry: frame.geometry, adjustments: frame.adjustments, analysis: frame.analysis,
            filmType: model.filmType, hiResVersion: model.hiResVersion,
            presetID: frame.presetID ?? model.presetID, batchPresetID: model.presetID,
            dust: model.effectiveDust(frame), showDustMask: model.showDustMask,
            compare: compare, wholeScan: wholeScan, viewport: v,
            pixels: CGSize(width: (v.width * layout.scaled.width * backingScale).rounded(),
                           height: (v.height * layout.scaled.height * backingScale).rounded())
        )
    }

    private func render(_ layout: CanvasLayout) async {
        let key = renderKey(layout)
        guard key.pixels.width >= 1, key.pixels.height >= 1 else { return }
        let image = await model.editorImage(
            for: frame.id, compare: wholeScan ? .edited : compare, wholeScan: wholeScan,
            viewport: key.viewport, maxPixels: key.pixels
        )
        if let image, !Task.isCancelled {
            rendered = Rendered(image: image, viewport: key.viewport, wholeScan: key.wholeScan, frameID: frame.id)
        }
    }

    // MARK: - Hints

    private var hint: String? {
        switch tool {
        case .view: return nil
        case .pickNeutral: return "Click something that should be neutral gray or white"
        case .crop: return frame.halfIndex == nil
            ? "Drag the box edges or drag inside to move it. Scan is shown unrotated."
            : "Drag the box edges, or the amber line to move the split. Scan is shown unrotated."
        }
    }

    private func hintLabel(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.7), in: Capsule())
            .padding(.top, 10)
            .allowsHitTesting(false)
    }

    // MARK: - Pan, zoom, scroll

    /// Changes zoom while keeping the image point under `anchor` (canvas coordinates) in place.
    private func setZoom(_ newZoom: CGFloat, anchor: CGPoint, _ layout: CanvasLayout) {
        let z = clampZoom(newZoom, layout)
        let unit = layout.unitPoint(anchor)
        zoom = z
        center = CGPoint(
            x: unit.x - (anchor.x - layout.container.width / 2) / (layout.fitted.width * z),
            y: unit.y - (anchor.y - layout.container.height / 2) / (layout.fitted.height * z)
        )
    }

    /// Fit <-> 100%, zooming in on `point`.
    private func toggleZoom(at point: CGPoint, _ layout: CanvasLayout) {
        if zoom > 1.01 {
            zoom = 1
            center = CGPoint(x: 0.5, y: 0.5)
        } else {
            setZoom(zoomFor100(layout), anchor: point, layout)
        }
    }

    private func handleScroll(_ event: NSEvent, _ layout: CanvasLayout) -> Bool {
        guard let pointer = scroll.pointer, tool == .view else { return false }
        switch event.type {
        case .magnify:
            setZoom(zoom * (1 + event.magnification), anchor: pointer, layout)
            return true
        case .smartMagnify:
            toggleZoom(at: pointer, layout)
            return true
        default:
            break
        }
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            setZoom(zoom * exp(event.scrollingDeltaY * 0.01), anchor: pointer, layout)
            return true
        }
        guard zoom > 1.001 else { return false }
        center = CGPoint(x: layout.center.x - event.scrollingDeltaX / layout.scaled.width,
                         y: layout.center.y - event.scrollingDeltaY / layout.scaled.height)
        return true
    }

    private func dragGesture(_ layout: CanvasLayout) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                switch tool {
                case .view:
                    guard zoom > 1.001 else { return }
                    if panStart == nil { panStart = layout.center }
                    let start = panStart ?? layout.center
                    center = CGPoint(x: start.x - value.translation.width / layout.scaled.width,
                                     y: start.y - value.translation.height / layout.scaled.height)
                case .crop:
                    cropDragChanged(value, layout)
                case .pickNeutral:
                    break
                }
            }
            .onEnded { _ in
                panStart = nil
                if tool == .crop { cropDragEnded() }
            }
    }

    // MARK: - Crop

    private var currentCrop: CGRect { draftCrop ?? frame.geometry.crop }

    /// Split position and the ends of the split line, in unit scan coordinates.
    private var splitLine: (position: CGFloat, horizontal: Bool, from: CGPoint, to: CGPoint)? {
        guard frame.halfIndex != nil, let source, let split = source.split else { return nil }
        let p = draftSplit ?? split.position
        let r = source.frameRect
        return split.horizontal
            ? (p, true, CGPoint(x: p, y: r.minY), CGPoint(x: p, y: r.maxY))
            : (p, false, CGPoint(x: r.minX, y: p), CGPoint(x: r.maxX, y: p))
    }

    @ViewBuilder
    private func cropOverlay(_ layout: CanvasLayout) -> some View {
        let box = layout.viewRect(currentCrop)
        // Dim everything outside the crop box.
        Path { p in
            p.addRect(CGRect(origin: .zero, size: layout.container))
            p.addRect(box)
        }
        .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)

        // The other half of a half-frame scan, for reference.
        if let sibling = model.frames.first(where: { $0.sourceID == frame.sourceID && $0.id != frame.id }) {
            Path { $0.addRect(layout.viewRect(sibling.geometry.crop)) }
                .stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .allowsHitTesting(false)
        }

        Path { $0.addRect(box) }
            .stroke(Color.white, lineWidth: 1.5)
            .allowsHitTesting(false)
        ForEach(Array(handlePoints(box).enumerated()), id: \.offset) { _, point in
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.white)
                .frame(width: 9, height: 9)
                .shadow(color: .black.opacity(0.6), radius: 2)
                .position(point)
                .allowsHitTesting(false)
        }

        if let line = splitLine {
            let a = layout.viewPoint(line.from)
            let b = layout.viewPoint(line.to)
            Path { p in
                p.move(to: a)
                p.addLine(to: b)
            }
            .stroke(Theme.accent, lineWidth: 2)
            .allowsHitTesting(false)
            Circle()
                .fill(Theme.accent)
                .frame(width: 14, height: 14)
                .shadow(color: .black.opacity(0.6), radius: 2)
                .position(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                .allowsHitTesting(false)
        }
    }

    private func handlePoints(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY),
         CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
    }

    private func cropTarget(at p: CGPoint, _ layout: CanvasLayout) -> CropDrag.Target? {
        let reach: CGFloat = 14
        if let line = splitLine {
            let a = layout.viewPoint(line.from)
            let b = layout.viewPoint(line.to)
            let onLine = line.horizontal
                ? abs(p.x - a.x) < reach && p.y > min(a.y, b.y) - reach && p.y < max(a.y, b.y) + reach
                : abs(p.y - a.y) < reach && p.x > min(a.x, b.x) - reach && p.x < max(a.x, b.x) + reach
            if onLine { return .split }
        }
        let r = layout.viewRect(currentCrop)
        let withinY = p.y > r.minY - reach && p.y < r.maxY + reach
        let withinX = p.x > r.minX - reach && p.x < r.maxX + reach
        let left = abs(p.x - r.minX) < reach && withinY
        let right = abs(p.x - r.maxX) < reach && withinY
        let top = abs(p.y - r.minY) < reach && withinX
        let bottom = abs(p.y - r.maxY) < reach && withinX
        if left || right || top || bottom {
            // An edge cannot be both sides at once on a tiny box; prefer the nearer one.
            return .edges(left: left && !(right && abs(p.x - r.maxX) < abs(p.x - r.minX)),
                          right: right && !(left && abs(p.x - r.minX) <= abs(p.x - r.maxX)),
                          top: top && !(bottom && abs(p.y - r.maxY) < abs(p.y - r.minY)),
                          bottom: bottom && !(top && abs(p.y - r.minY) <= abs(p.y - r.maxY)))
        }
        return r.contains(p) ? .move : nil
    }

    private func cropDragChanged(_ value: DragGesture.Value, _ layout: CanvasLayout) {
        if cropDrag == nil {
            guard let target = cropTarget(at: value.startLocation, layout) else { return }
            cropDrag = CropDrag(target: target, startRect: currentCrop, startSplit: splitLine?.position ?? 0.5)
        }
        guard let drag = cropDrag else { return }
        let dx = value.translation.width / layout.scaled.width
        let dy = value.translation.height / layout.scaled.height
        let minSize = AppModel.minCrop
        let s = drag.startRect

        switch drag.target {
        case .edges(let left, let right, let top, let bottom):
            var minX = s.minX, maxX = s.maxX, minY = s.minY, maxY = s.maxY
            if left { minX = min(max(0, s.minX + dx), maxX - minSize) }
            if right { maxX = max(min(1, s.maxX + dx), minX + minSize) }
            if top { minY = min(max(0, s.minY + dy), maxY - minSize) }
            if bottom { maxY = max(min(1, s.maxY + dy), minY + minSize) }
            draftCrop = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        case .move:
            let x = min(max(0, s.minX + dx), 1 - s.width)
            let y = min(max(0, s.minY + dy), 1 - s.height)
            draftCrop = CGRect(x: x, y: y, width: s.width, height: s.height)
        case .split:
            guard let source, let split = source.split else { return }
            let lower = split.horizontal ? source.frameRect.minX : source.frameRect.minY
            let upper = split.horizontal ? source.frameRect.maxX : source.frameRect.maxY
            let span = upper - lower
            let moved = drag.startSplit + (split.horizontal ? dx : dy)
            draftSplit = min(max(moved, lower + span * 0.3), lower + span * 0.7)
        }
    }

    private func cropDragEnded() {
        if let rect = draftCrop { model.setCropRect(frame.id, rect) }
        if let position = draftSplit { model.setSplit(sourceID: frame.sourceID, position: position) }
        draftCrop = nil
        draftSplit = nil
        cropDrag = nil
    }
}
