import NegativeLabCore
import SwiftUI

struct EditorView: View {
    @EnvironmentObject var model: AppModel
    let frameID: FilmFrame.ID
    @State private var tool: CanvasTool = .view
    @State private var compare: CompareMode = .edited
    @State private var zoom: CGFloat = 1
    @State private var center = CGPoint(x: 0.5, y: 0.5)
    @State private var zoomAt100: CGFloat = 1

    private struct LoadKey: Equatable {
        var sourceID: UUID
        var full: Bool
    }

    var body: some View {
        if let frame = model.frame(frameID) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    header(frame)
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    CanvasView(frame: frame, compare: compare, tool: $tool, zoom: $zoom, center: $center, zoomAt100: $zoomAt100)
                        .opacity(frame.rejected ? 0.45 : 1)
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    viewBar
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    Filmstrip(frameID: frameID)
                }
                Rectangle().fill(Theme.hairline).frame(width: 1)
                Inspector(frame: frame, tool: $tool)
                    .frame(width: 280)
                    .background(Theme.panel)
            }
            // Full resolution is only loaded once the user zooms in.
            .task(id: LoadKey(sourceID: frame.sourceID, full: zoom > 1.01)) {
                await model.loadHiRes(for: frameID, full: zoom > 1.01)
            }
            .onChange(of: frameID) {
                tool = .view
                compare = .edited
                zoom = 1
                center = CGPoint(x: 0.5, y: 0.5)
            }
            .onDisappear { model.releaseHiRes() }
            .onAppear {
                // UI checks: NEGATIVELAB_EDITOR_STATE=crop|zoom|pick opens the editor in that state.
                switch ProcessInfo.processInfo.environment["NEGATIVELAB_EDITOR_STATE"] {
                case "crop": tool = .crop
                case "pick": tool = .pickNeutral
                case "zoom":
                    zoom = 4
                    center = CGPoint(x: 0.6, y: 0.45)
                default: break
                }
            }
        }
    }

    private func header(_ frame: FilmFrame) -> some View {
        let position = (model.frames.firstIndex { $0.id == frame.id } ?? 0) + 1
        return ZStack {
            VStack(spacing: 1) {
                HStack(spacing: 6) {
                    Text(model.name(for: frame))
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    if frame.rejected {
                        Text("REJECTED")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.red.opacity(0.8), in: Capsule())
                    }
                }
                Text("\(position) of \(model.frames.count)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button {
                    model.selection = nil
                } label: {
                    Label("All Frames", systemImage: "chevron.left")
                }
                .keyboardShortcut(.escape, modifiers: [])
                .help("Back to the grid (Esc)")
                Spacer()
                ControlGroup {
                    Button("Previous", systemImage: "chevron.left") { model.select(offset: -1) }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .disabled(position <= 1)
                    Button("Next", systemImage: "chevron.right") { model.select(offset: 1) }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .disabled(position >= model.frames.count)
                }
                .labelStyle(.iconOnly)
                .fixedSize()
                .help("Previous / next frame (arrow keys)")
            }
        }
        .tint(Theme.neutralTint)
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Theme.panel)
    }

    /// Compare switch on the left, zoom controls on the right.
    private var viewBar: some View {
        let cropping = tool == .crop
        let percent = Int((zoom / zoomAt100 * 100).rounded())
        return HStack(spacing: 10) {
            Picker("Show", selection: $compare) {
                ForEach(CompareMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(cropping)
            .help("Edited: with your changes. Auto: the automatic result. Scan: the unconverted scan. Press \\ to flip between Edited and Auto.")
            Button("Toggle Before/After") { compare = compare == .edited ? .auto : .edited }
                .keyboardShortcut("\\", modifiers: [])
                .hidden()
                .frame(width: 0, height: 0)

            Spacer()

            Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom = max(1, zoom / 1.5) }
                .disabled(cropping || zoom <= 1.001)
            Menu {
                Button("Fit") { zoom = 1 }
                Button("100%") { zoom = max(1, zoomAt100) }
                Button("200%") { zoom = max(1, zoomAt100 * 2) }
            } label: {
                Text(zoom <= 1.001 ? "Fit" : "\(percent)%")
                    .monospacedDigit()
                    .frame(width: 44)
            }
            .menuStyle(.button)
            .fixedSize()
            .disabled(cropping)
            .help("Zoom. Pinch, double-click, or hold ⌘ and scroll.")
            Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom = min(max(1, zoomAt100 * 2), zoom * 1.5) }
                .disabled(cropping || zoom >= zoomAt100 * 2 - 0.001)
            Button("Toggle Zoom") { zoom = zoom > 1.01 ? 1 : max(1, zoomAt100) }
                .keyboardShortcut("z", modifiers: [])
                .hidden()
                .frame(width: 0, height: 0)
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .tint(Theme.neutralTint)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Theme.panel)
    }
}

/// Row of every frame's thumbnail for jumping between frames.
private struct Filmstrip: View {
    @EnvironmentObject var model: AppModel
    let frameID: FilmFrame.ID

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(model.frames) { frame in
                        ZStack {
                            Theme.canvas
                            if let thumbnail = frame.thumbnail {
                                Image(decorative: thumbnail, scale: 1)
                                    .resizable()
                                    .scaledToFit()
                            }
                        }
                        .frame(width: 78, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay {
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(frame.id == frameID ? Theme.accent : Theme.hairline,
                                              lineWidth: frame.id == frameID ? 2 : 1)
                        }
                        .opacity(frame.id == frameID ? 1 : 0.6)
                        .id(frame.id)
                        .onTapGesture { model.selection = frame.id }
                    }
                }
                .padding(.horizontal, 10)
            }
            .onAppear { proxy.scrollTo(frameID, anchor: .center) }
            .onChange(of: frameID) {
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(frameID, anchor: .center) }
            }
        }
        .frame(height: 72)
        .background(Theme.panel)
    }
}

private struct AdjustSlider: View {
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(label)
                    .font(.callout)
                Spacer()
                Text(value, format: .number.precision(.fractionLength(2)).sign(strategy: .always(includingZero: false)))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(value == 0 ? .tertiary : .primary)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { value = 0 }
            .help("Double-click to reset")
            Slider(value: $value, in: range)
                .controlSize(.small)
                .tint(Theme.accent)
        }
    }
}

private struct Inspector: View {
    @EnvironmentObject var model: AppModel
    let frame: FilmFrame
    @Binding var tool: CanvasTool

    private func adjustment(_ keyPath: WritableKeyPath<Adjustments, Float>) -> Binding<Float> {
        Binding(
            get: { frame.adjustments[keyPath: keyPath] },
            set: { value in model.update(frame.id, coalesce: "tone") { $0.adjustments[keyPath: keyPath] = value } }
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Panel(title: "Tone & Color") {
                    AdjustSlider(label: "Exposure", value: adjustment(\.exposure), range: -2...2)
                    AdjustSlider(label: "Contrast", value: adjustment(\.contrast), range: -1...1)
                    AdjustSlider(label: "Warmth", value: adjustment(\.warmth), range: -1...1)
                    AdjustSlider(label: "Tint", value: adjustment(\.tint), range: -1...1)
                    HStack {
                        Button {
                            tool = tool == .pickNeutral ? .view : .pickNeutral
                        } label: {
                            Label(tool == .pickNeutral ? "Cancel" : "Pick Neutral", systemImage: "eyedropper")
                        }
                        .disabled(model.filmType == .bwNegative)
                        .help("Click something in the picture that should be gray or white to remove a color cast")
                        Spacer()
                        Button("Reset") { model.update(frame.id) { $0.adjustments = Adjustments() } }
                            .disabled(frame.adjustments == Adjustments())
                    }
                    .controlSize(.small)
                }

                Panel(title: "Look & Dust") {
                    Field(label: "Look") {
                        MenuField(
                            options: [(String?.none, "Batch setting")]
                                + FilmPresets.presets(for: model.filmType).map { (String?.some($0.id), $0.name) },
                            selection: Binding(
                                get: { frame.presetID },
                                set: { value in model.update(frame.id) { $0.presetID = value } }
                            ),
                            separatesFirst: true
                        )
                    }
                    Field(label: "Dust removal") {
                        MenuField(
                            options: [(DustStrength?.none, "Batch setting")]
                                + DustStrength.allCases.map { (DustStrength?.some($0), $0.label) },
                            selection: Binding(
                                get: { frame.dust },
                                set: { value in model.update(frame.id) { $0.dust = value } }
                            ),
                            separatesFirst: true
                        )
                    }
                    Toggle("Show what gets removed", isOn: $model.showDustMask)
                        .toggleStyle(.switch)
                        .tint(Theme.accent)
                        .controlSize(.mini)
                        .font(.callout)
                        .disabled(model.effectiveDust(frame) == .off)
                        .help("Marks in red the pixels dust removal will replace")
                }

                Panel(title: "Orientation") {
                    HStack(spacing: 6) {
                        orientButton("Rotate Left", "rotate.left") { $0.quarterTurns = ($0.quarterTurns + 3) % 4 }
                        orientButton("Rotate Right", "rotate.right") { $0.quarterTurns = ($0.quarterTurns + 1) % 4 }
                        orientButton("Flip Horizontal", "arrow.left.and.right.righttriangle.left.righttriangle.right") { $0.flipH.toggle() }
                        orientButton("Flip Vertical", "arrow.up.and.down.righttriangle.up.righttriangle.down") { $0.flipV.toggle() }
                    }
                }

                Panel(title: "Crop") {
                    Button {
                        tool = tool == .crop ? .view : .crop
                    } label: {
                        Label(tool == .crop ? "Done" : "Adjust on Image", systemImage: "crop")
                            .frame(maxWidth: .infinity)
                    }
                    .help("Show the whole scan and drag the crop box" + (frame.halfIndex == nil ? "" : " or the split line"))
                    ForEach(CropEdge.allCases) { edge in
                        HStack {
                            Text(edge.rawValue)
                                .font(.callout)
                            Spacer()
                            ControlGroup {
                                Button("Crop less", systemImage: "minus") { model.nudge(frame.id, edge: edge, inward: false) }
                                Button("Crop more", systemImage: "plus") { model.nudge(frame.id, edge: edge, inward: true) }
                            }
                            .labelStyle(.iconOnly)
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }
                    Text("Edges refer to the scan before rotation.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                if frame.halfIndex != nil, let source = model.source(frame.sourceID), let split = source.split {
                    Panel(title: "Half-Frame Split") {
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
                        .controlSize(.small)
                        .tint(Theme.accent)
                        Text("Moves the dividing line between the two pictures.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                Button {
                    model.toggleRejected(frame.id)
                } label: {
                    Label(frame.rejected ? "Restore Frame" : "Reject Frame", systemImage: frame.rejected ? "arrow.uturn.backward" : "xmark.bin")
                        .frame(maxWidth: .infinity)
                }
                .keyboardShortcut("x", modifiers: [])
                .help("Rejected frames stay in the batch but are skipped on export (X)")

                Button {
                    model.applyAdjustmentsToAll(from: frame.id)
                } label: {
                    Label("Apply Tone, Look & Dust to All", systemImage: "square.on.square")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .help("Copy these settings to every frame. Crop and rotation are not copied.")
                .padding(.top, 4)
            }
            .padding(12)
        }
        .tint(Theme.neutralTint)
    }

    private func orientButton(_ title: String, _ symbol: String, _ change: @escaping (inout FrameGeometry) -> Void) -> some View {
        Button {
            model.update(frame.id) { change(&$0.geometry) }
        } label: {
            Image(systemName: symbol)
                .frame(maxWidth: .infinity)
        }
        .help(title)
    }
}
