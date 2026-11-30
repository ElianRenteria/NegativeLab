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
    var presetID: String
    var dust: DustStrength
    var showDustMask: Bool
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
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    ZStack {
                        Theme.canvas
                        if let image = preview ?? frame.thumbnail {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .shadow(color: .black.opacity(0.5), radius: 14, y: 4)
                                .padding(24)
                        } else {
                            ProgressView()
                        }
                    }
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    Filmstrip(frameID: frameID)
                }
                Rectangle().fill(Theme.hairline).frame(width: 1)
                Inspector(frame: frame)
                    .frame(width: 280)
                    .background(Theme.panel)
            }
            .task(id: frame.sourceID) {
                await model.loadHiRes(for: frameID)
            }
            .task(id: PreviewKey(
                id: frame.id, geometry: frame.geometry, adjustments: frame.adjustments,
                analysis: frame.analysis, filmType: model.filmType, hiResVersion: model.hiResVersion,
                presetID: frame.presetID ?? model.presetID, dust: model.effectiveDust(frame),
                showDustMask: model.showDustMask
            )) {
                if let image = await model.editorImage(for: frameID), !Task.isCancelled {
                    preview = image
                }
            }
            .onChange(of: frameID) { preview = nil }
        }
    }

    private func header(_ frame: FilmFrame) -> some View {
        let position = (model.frames.firstIndex { $0.id == frame.id } ?? 0) + 1
        return ZStack {
            VStack(spacing: 1) {
                Text(model.name(for: frame))
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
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

    private func adjustment(_ keyPath: WritableKeyPath<Adjustments, Float>) -> Binding<Float> {
        Binding(
            get: { frame.adjustments[keyPath: keyPath] },
            set: { value in model.update(frame.id) { $0.adjustments[keyPath: keyPath] = value } }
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
                    Button("Reset Tone & Color") { model.update(frame.id) { $0.adjustments = Adjustments() } }
                        .controlSize(.small)
                        .disabled(frame.adjustments == Adjustments())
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
