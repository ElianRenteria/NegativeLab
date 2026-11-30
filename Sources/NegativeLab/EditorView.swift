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

                section("Look & Dust") {
                    Picker("Look", selection: Binding(
                        get: { frame.presetID },
                        set: { value in model.update(frame.id) { $0.presetID = value } }
                    )) {
                        Text("Batch setting").tag(String?.none)
                        Divider()
                        ForEach(FilmPresets.presets(for: model.filmType)) { Text($0.name).tag(String?.some($0.id)) }
                    }
                    Picker("Dust", selection: Binding(
                        get: { frame.dust },
                        set: { value in model.update(frame.id) { $0.dust = value } }
                    )) {
                        Text("Batch setting").tag(DustStrength?.none)
                        Divider()
                        ForEach(DustStrength.allCases, id: \.self) { Text($0.label).tag(DustStrength?.some($0)) }
                    }
                    Toggle("Show what dust removal changes", isOn: $model.showDustMask)
                        .disabled(model.effectiveDust(frame) == .off)
                        .help("Marks in red the pixels that will be replaced")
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
