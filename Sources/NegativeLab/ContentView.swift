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
                Picker("Look", selection: Binding(get: { model.presetID }, set: { model.setPreset($0) })) {
                    ForEach(FilmPresets.presets(for: model.filmType)) { Text($0.name).tag($0.id) }
                }
                .help("Film stock look for the batch. Hand-tuned approximations.")
                Picker("Dust", selection: Binding(get: { model.dust }, set: { model.setDust($0) })) {
                    ForEach(DustStrength.allCases, id: \.self) { Text("Dust: \($0.label)").tag($0) }
                }
                .help("Automatic dust removal. Can also erase small real highlights, so check a frame first.")
                Toggle("Match roll", isOn: Binding(get: { model.rollConsistency }, set: { model.setRollConsistency($0) }))
                    .toggleStyle(.checkbox)
                    .help("Share one color balance across all frames. Turn off when the batch mixes different rolls.")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Add Scans", systemImage: "plus") { model.openPanel() }
                    .help("Add scans")
                Button("Close Batch", systemImage: "xmark.circle") { model.removeAll() }
                    .disabled(model.sources.isEmpty || model.status != nil)
                    .help("Close this batch. It stays in Recent Sessions.")
                Button("Export All", systemImage: "square.and.arrow.up") { showExport = true }
                    .disabled(model.frames.isEmpty || model.status != nil)
                    .help("Export all frames")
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
            if !model.sessions.isEmpty {
                RecentSessionsView()
                    .padding(.top, 18)
            }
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

struct RecentSessionsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent Sessions")
                .font(.headline)
            ForEach(model.sessions.prefix(6)) { session in
                HStack {
                    Button {
                        model.open(session)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(session.name)
                            Text("\(session.frames.count) frames · \(session.filmType.label) · \(session.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button("Delete Session", systemImage: "trash") { model.deleteSession(session.id) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Forget this session. Your scan files are not touched.")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .frame(width: 420)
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
