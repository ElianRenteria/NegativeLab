import NegativeLabCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var showExport = false
    @State private var dropTargeted = false
    @AppStorage("thumbnailSize") private var thumbnailSize = 240.0

    private var editingFrame: FilmFrame? {
        model.selection.flatMap { model.frame($0) }
    }

    var body: some View {
        HStack(spacing: 0) {
            BatchSidebar()
                .frame(width: 232)
            Rectangle().fill(Theme.hairline).frame(width: 1)
            VStack(spacing: 0) {
                Group {
                    if model.sources.isEmpty {
                        DropZoneView(targeted: dropTargeted)
                    } else if let frame = editingFrame {
                        EditorView(frameID: frame.id)
                    } else {
                        GridView(thumbnailSize: thumbnailSize)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !model.sources.isEmpty {
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    StatusBar(thumbnailSize: $thumbnailSize, showsSize: editingFrame == nil)
                }
            }
            .background(Theme.canvas)
            .overlay {
                if dropTargeted && !model.sources.isEmpty {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Theme.accent, lineWidth: 3)
                        .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            model.handleDrop(providers)
            return true
        }
        .animation(.easeOut(duration: 0.15), value: dropTargeted)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.openPanel()
                } label: {
                    Label("Add Scans", systemImage: "plus")
                }
                .tint(Theme.neutralTint)
                .help("Add scan files or a folder (⌘O)")
            }
            // Its own item, with room inside the pill and away from the window corner.
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showExport = true
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "square.and.arrow.up")
                        Text("Export")
                    }
                    .fontWeight(.medium)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 2)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.frames.contains { !$0.rejected } || model.status != nil)
                .help("Export every frame that is not rejected, at full resolution")
                .padding(.leading, 6)
                .padding(.trailing, 4)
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
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Sidebar

struct BatchSidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel(text: "Batch")

            Field(label: "Film") {
                MenuField(
                    options: FilmType.allCases.map { ($0, $0.label) },
                    selection: Binding(get: { model.filmType }, set: { model.setFilmType($0) })
                )
            }

            Field(label: "Format") {
                Picker("Format", selection: Binding(get: { model.format }, set: { model.setFormat($0) })) {
                    ForEach(FrameFormat.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .help("Half frame splits each scan into two pictures")
            }

            Field(label: "Look") {
                MenuField(
                    options: FilmPresets.presets(for: model.filmType).map { ($0.id, $0.name) },
                    selection: Binding(get: { model.presetID }, set: { model.setPreset($0) })
                )
                .help("Film stock look for the batch. Hand-tuned approximations.")
            }

            Field(label: "Dust removal") {
                MenuField(
                    options: DustStrength.allCases.map { ($0, $0.label) },
                    selection: Binding(get: { model.dust }, set: { model.setDust($0) })
                )
                .help("Can also erase small real highlights. Check a frame in the editor first.")
            }

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Match roll")
                    Text("One color balance for all frames")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Toggle("Match roll", isOn: Binding(get: { model.rollConsistency }, set: { model.setRollConsistency($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .help("Turn off when the batch mixes different rolls")

            Spacer()

            if !model.sources.isEmpty {
                Button {
                    model.removeAll()
                } label: {
                    Label("Close Batch", systemImage: "xmark")
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(.primary)
                }
                .tint(Theme.neutralTint)
                .disabled(model.status != nil)
                .help("Close this batch. It stays in Recent Sessions.")
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.panel)
    }
}

// MARK: - Empty state

struct DropZoneView: View {
    @EnvironmentObject var model: AppModel
    let targeted: Bool

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Theme.accent.opacity(targeted ? 0.28 : 0.14))
                        .frame(width: 96, height: 96)
                    Image(systemName: "film.stack")
                        .font(.system(size: 38, weight: .regular))
                        .foregroundStyle(Theme.accent)
                }
                .scaleEffect(targeted ? 1.08 : 1)
                Text(targeted ? "Release to add scans" : "Drop your negative scans")
                    .font(.title2.weight(.semibold))
                Text("RAW files or a whole folder. They convert automatically.")
                    .foregroundStyle(.secondary)
                Button {
                    model.openPanel()
                } label: {
                    Text("Choose Files…")
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 4)
                Text("CR3 · ARW · NEF · RAF · DNG · TIFF")
                    .font(.caption)
                    .kerning(0.6)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 44)
            .frame(maxWidth: 560)
            .background {
                RoundedRectangle(cornerRadius: 18)
                    .fill(Theme.panel.opacity(targeted ? 1 : 0.6))
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(
                        targeted ? Theme.accent : Color.white.opacity(0.14),
                        style: StrokeStyle(lineWidth: targeted ? 2 : 1.5, dash: targeted ? [] : [7, 6])
                    )
            }

            if !model.sessions.isEmpty {
                RecentSessionsView()
                    .frame(maxWidth: 560)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }
}

struct RecentSessionsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Recent sessions")
            VStack(spacing: 0) {
                let recent = Array(model.sessions.prefix(5))
                ForEach(recent) { session in
                    SessionRow(session: session)
                    if session.id != recent.last?.id {
                        Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 44)
                    }
                }
            }
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct SessionRow: View {
    @EnvironmentObject var model: AppModel
    let session: Session
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.name)
                    .lineLimit(1)
                Text("\(session.frames.count) frames · \(session.filmType.label) · \(session.updatedAt.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if hovering {
                Button("Forget Session", systemImage: "trash") { model.deleteSession(session.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Forget this session. Your scan files are not touched.")
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(hovering ? Color.white.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.open(session) }
    }
}

// MARK: - Grid

struct GridView: View {
    @EnvironmentObject var model: AppModel
    let thumbnailSize: Double

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: thumbnailSize, maximum: thumbnailSize * 1.5), spacing: 14)], spacing: 14) {
                ForEach(model.frames) { frame in
                    FrameCell(frame: frame, name: model.name(for: frame), height: thumbnailSize * 0.72)
                        .onTapGesture { model.selection = frame.id }
                        .contextMenu {
                            Button("Open") { model.selection = frame.id }
                            Button(frame.rejected ? "Restore Frame" : "Reject Frame") { model.toggleRejected(frame.id) }
                        }
                }
                ForEach(model.sources.filter { $0.error != nil }) { source in
                    ErrorCell(name: source.url.lastPathComponent, message: source.error ?? "", height: thumbnailSize * 0.72)
                }
            }
            .padding(18)
        }
    }
}

struct FrameCell: View {
    let frame: FilmFrame
    let name: String
    let height: Double
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Theme.canvas
                if let thumbnail = frame.thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(6)
                        .opacity(frame.rejected ? 0.3 : 1)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if frame.rejected {
                    Label("Rejected", systemImage: "xmark")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.red.opacity(0.85), in: Capsule())
                        .padding(8)
                        .help("Skipped on export. Right-click to restore.")
                } else if frame.needsReview {
                    Label("Check crop", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.yellow, in: Capsule())
                        .foregroundStyle(.black)
                        .padding(8)
                        .help("Automatic frame or split detection was unsure. Open to check.")
                }
            }
            .frame(height: height)
            HStack(spacing: 6) {
                Text(name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if frame.adjustments != Adjustments() || frame.presetID != nil || frame.dust != nil {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption2)
                        .foregroundStyle(Theme.accent)
                        .help("Edited")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
        }
        .background(hovering ? Theme.cardHover : Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(hovering ? Theme.accent.opacity(0.9) : Theme.hairline, lineWidth: hovering ? 1.5 : 1)
        }
        .shadow(color: .black.opacity(0.35), radius: hovering ? 8 : 3, y: 2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct ErrorCell: View {
    let name: String
    let message: String
    let height: Double

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(systemName: "exclamationmark.octagon")
                    .font(.title2)
                    .foregroundStyle(.red)
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Theme.canvas)
            Text(name)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.35), lineWidth: 1) }
    }
}

// MARK: - Status bar

struct StatusBar: View {
    @EnvironmentObject var model: AppModel
    @Binding var thumbnailSize: Double
    let showsSize: Bool

    private var summary: String {
        let count = model.frames.count
        var parts = ["\(count) \(count == 1 ? "frame" : "frames")"]
        let review = model.frames.filter { $0.needsReview && !$0.rejected }.count
        if review > 0 { parts.append("\(review) to check") }
        let rejected = model.frames.filter(\.rejected).count
        if rejected > 0 { parts.append("\(rejected) rejected") }
        let failed = model.sources.filter { $0.error != nil }.count
        if failed > 0 { parts.append("\(failed) unreadable") }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        HStack(spacing: 10) {
            if let status = model.status {
                ProgressView().controlSize(.small)
                Text(status)
            } else {
                Text(summary)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if showsSize {
                Image(systemName: "square.grid.3x3")
                    .foregroundStyle(.secondary)
                Slider(value: $thumbnailSize, in: 150...420)
                    .controlSize(.mini)
                    .frame(width: 120)
                    .help("Thumbnail size")
                Image(systemName: "square.grid.2x2")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .monospacedDigit()
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(Theme.panel)
    }
}
