import Foundation

public struct SessionSource: Codable, Equatable, Sendable {
    public var path: String
    /// Manually set half-frame split position, when the scan has one.
    public var splitPosition: Double?

    public init(path: String, splitPosition: Double? = nil) {
        self.path = path
        self.splitPosition = splitPosition
    }
}

public struct SessionFrame: Codable, Equatable, Sendable {
    public var sourcePath: String
    public var halfIndex: Int?
    public var geometry: FrameGeometry
    public var adjustments: Adjustments
    /// nil = use the batch preset.
    public var presetID: String?
    /// nil = use the batch dust setting.
    public var dust: DustStrength?
    /// Rejected frames are skipped on export. nil in sessions saved before this existed.
    public var rejected: Bool?

    public init(sourcePath: String, halfIndex: Int?, geometry: FrameGeometry, adjustments: Adjustments,
                presetID: String? = nil, dust: DustStrength? = nil, rejected: Bool? = nil) {
        self.rejected = rejected
        self.sourcePath = sourcePath
        self.halfIndex = halfIndex
        self.geometry = geometry
        self.adjustments = adjustments
        self.presetID = presetID
        self.dust = dust
    }
}

/// A batch of scans with its settings and per-frame edits. Holds no pixel data.
public struct Session: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var updatedAt: Date
    public var filmType: FilmType
    public var format: FrameFormat
    public var rollConsistency: Bool
    public var presetID: String
    public var dust: DustStrength
    public var sources: [SessionSource]
    public var frames: [SessionFrame]

    public init(id: UUID, name: String, updatedAt: Date, filmType: FilmType, format: FrameFormat,
                rollConsistency: Bool, presetID: String, dust: DustStrength,
                sources: [SessionSource], frames: [SessionFrame]) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
        self.filmType = filmType
        self.format = format
        self.rollConsistency = rollConsistency
        self.presetID = presetID
        self.dust = dust
        self.sources = sources
        self.frames = frames
    }
}

/// Saves sessions as one JSON file each.
public struct SessionStore: Sendable {
    public let directory: URL

    public static var defaultDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("NegativeLab/Sessions", isDirectory: true)
    }

    public init(directory: URL = SessionStore.defaultDirectory) {
        self.directory = directory
    }

    func url(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    public func save(_ session: Session) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(session).write(to: url(for: session.id), options: .atomic)
    }

    /// Saved sessions, most recently updated first. Unreadable files are skipped.
    public func list() -> [Session] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Session.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func delete(id: UUID) throws {
        let file = url(for: id)
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }
}
