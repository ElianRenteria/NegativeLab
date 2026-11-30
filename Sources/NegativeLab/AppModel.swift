import AppKit
import Combine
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
    /// nil = use the batch look.
    var presetID: String?
    /// nil = use the batch dust setting.
    var dust: DustStrength?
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
    /// Batch film stock look; frames can override it.
    @Published private(set) var presetID = FilmPresets.neutralID
    /// Batch dust removal strength; frames can override it.
    @Published private(set) var dust: DustStrength = .off
    /// Editor only: tint detected dust instead of removing it.
    @Published var showDustMask = false
    @Published private(set) var sessions: [Session] = []
    @Published var selection: FilmFrame.ID?
    /// Non-nil while background work is running.
    @Published var status: String?
    @Published var exportErrors: [String] = []
    /// Bumped when the editor's high-resolution proxy changes.
    @Published private(set) var hiResVersion = 0

    private var hiRes: (sourceID: UUID, image: CIImage)?

    private let store = SessionStore()
    private var sessionID: UUID?
    private var sessionName = ""
    private var lastSaved: Session?
    private var autosave: AnyCancellable?

    init() {
        sessions = store.list()
        // Save shortly after any change settles.
        autosave = objectWillChange
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.saveSession() }
            }
    }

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
        return FrameSpec(
            geometry: frame.geometry, filmType: filmType, analysis: analysis, adjustments: frame.adjustments,
            look: FilmPresets.look(id: frame.presetID ?? presetID, film: filmType),
            dust: effectiveDust(frame)
        )
    }

    func effectiveDust(_ frame: FilmFrame) -> DustStrength { frame.dust ?? dust }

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
        if sessionID == nil {
            sessionID = UUID()
            sessionName = new[0].url.deletingLastPathComponent().lastPathComponent
            lastSaved = nil
        }
        sources.append(contentsOf: new)
        Task { await analyze(sourceIDs: new.map(\.id)) }
    }

    func removeAll() {
        sources = []
        frames = []
        selection = nil
        hiRes = nil
        exportErrors = []
        showDustMask = false
        sessionID = nil
        lastSaved = nil
    }

    // MARK: - Batch settings

    func setFilmType(_ value: FilmType) {
        guard value != filmType else { return }
        filmType = value
        presetID = FilmPresets.neutralID // looks are specific to a film type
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

    func setPreset(_ id: String) {
        guard id != presetID else { return }
        presetID = id
        rerenderAll()
    }

    func setDust(_ value: DustStrength) {
        guard value != dust else { return }
        dust = value
        rerenderAll()
    }

    private func rerenderAll() {
        let ids = frames.map(\.id)
        Task { for id in ids { await renderThumbnail(id) } }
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
        // UI checks: `open -a NegativeLab scans --env NEGATIVELAB_OPEN_EDITOR=1` lands in the editor.
        if ProcessInfo.processInfo.environment["NEGATIVELAB_OPEN_EDITOR"] != nil, selection == nil {
            selection = frames.first?.id
        }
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
        let resolved = Pipeline.resolveAll(
            indices.map { frames[$0].stats! }, rollConsistency: rollConsistency, filmType: filmType
        )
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

    /// Copies tone, color, look and dust settings (never crop or split) to every frame.
    func applyAdjustmentsToAll(from id: FilmFrame.ID) {
        guard let source = frame(id) else { return }
        for i in frames.indices {
            frames[i].adjustments = source.adjustments
            frames[i].presetID = source.presetID
            frames[i].dust = source.dust
        }
        rerenderAll()
    }

    /// Sets a frame's crop and recomputes its statistics. Does not re-render.
    private func applyCrop(_ i: Int, _ crop: CGRect) {
        guard let proxy = source(frames[i].sourceID)?.proxy else { return }
        frames[i].geometry.crop = crop
        frames[i].stats = Pipeline.stats(proxy: proxy, crop: crop, filmType: filmType, baseDensity: frames[i].stats?.base)
        frames[i].needsReview = false
    }

    private func setCrop(_ id: FilmFrame.ID, _ crop: CGRect) {
        guard let i = index(id) else { return }
        applyCrop(i, crop)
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
        let showMask = showDustMask
        return await Task.detached { Pipeline.renderCGImage(linear: linear, spec: spec, showDustMask: showMask) }.value
    }

    // MARK: - Sessions

    private func saveSession() {
        guard let sessionID, status == nil, !sources.isEmpty else { return }
        var session = Session(
            id: sessionID, name: sessionName, updatedAt: Date(timeIntervalSince1970: 0),
            filmType: filmType, format: format, rollConsistency: rollConsistency, presetID: presetID, dust: dust,
            sources: sources.map { SessionSource(path: $0.url.path, splitPosition: $0.split.map { Double($0.position) }) },
            frames: frames.compactMap { f in
                source(f.sourceID).map {
                    SessionFrame(sourcePath: $0.url.path, halfIndex: f.halfIndex, geometry: f.geometry,
                                 adjustments: f.adjustments, presetID: f.presetID, dust: f.dust)
                }
            }
        )
        guard session != lastSaved else { return }
        lastSaved = session
        session.updatedAt = Date()
        try? store.save(session)
        sessions = store.list()
    }

    /// Reopens a saved session: re-analyzes its scans, then puts the saved edits back.
    func open(_ session: Session) {
        removeAll()
        sessionID = session.id
        sessionName = session.name
        filmType = session.filmType
        format = session.format
        rollConsistency = session.rollConsistency
        presetID = session.presetID
        dust = session.dust
        sources = session.sources.map { ScanSource(url: URL(fileURLWithPath: $0.path)) }
        let ids = sources.map(\.id)
        Task {
            await analyze(sourceIDs: ids)
            restoreEdits(from: session)
            await updateAnalyses()
            for id in frames.map(\.id) { await renderThumbnail(id) }
        }
    }

    private func restoreEdits(from session: Session) {
        for saved in session.sources {
            guard let position = saved.splitPosition,
                  let si = sources.firstIndex(where: { $0.url.path == saved.path }),
                  var split = sources[si].split, abs(split.position - CGFloat(position)) > 1e-6
            else { continue }
            split.position = CGFloat(position)
            split.confident = true
            sources[si].split = split
        }
        for saved in session.frames {
            guard let i = frames.firstIndex(where: {
                $0.halfIndex == saved.halfIndex && source($0.sourceID)?.url.path == saved.sourcePath
            }) else { continue }
            if frames[i].geometry.crop != saved.geometry.crop { applyCrop(i, saved.geometry.crop) }
            frames[i].geometry = saved.geometry
            frames[i].adjustments = saved.adjustments
            frames[i].presetID = saved.presetID
            frames[i].dust = saved.dust
        }
    }

    func deleteSession(_ id: UUID) {
        try? store.delete(id: id)
        if id == sessionID { sessionID = nil }
        sessions = store.list()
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
