import CoreGraphics
import XCTest
@testable import NegativeLabCore

final class SessionStoreTests: XCTestCase {
    func session(name: String, updated: TimeInterval) -> Session {
        var geometry = FrameGeometry(crop: CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.6))
        geometry.quarterTurns = 1
        geometry.flipH = true
        var adjustments = Adjustments()
        adjustments.exposure = 0.5
        adjustments.tint = -0.25
        return Session(
            id: UUID(), name: name, updatedAt: Date(timeIntervalSince1970: updated),
            filmType: .slide, format: .half, rollConsistency: false, presetID: "velvia50", dust: .medium,
            sources: [SessionSource(path: "/scans/a.cr3", splitPosition: 0.52), SessionSource(path: "/scans/b.cr3")],
            frames: [
                SessionFrame(sourcePath: "/scans/a.cr3", halfIndex: 0, geometry: geometry, adjustments: adjustments,
                             presetID: "provia100f", dust: .high),
                SessionFrame(sourcePath: "/scans/a.cr3", halfIndex: 1, geometry: geometry, adjustments: Adjustments()),
            ]
        )
    }

    func testSaveAndListRoundTrip() throws {
        let store = SessionStore(directory: TestSupport.tempDir().appendingPathComponent("Sessions"))
        let s = session(name: "Roll 12", updated: 1_000_000)
        try store.save(s)
        XCTAssertEqual(store.list(), [s])
    }

    func testListIsNewestFirstAndSaveReplaces() throws {
        let store = SessionStore(directory: TestSupport.tempDir())
        var old = session(name: "old", updated: 100)
        let new = session(name: "new", updated: 200)
        try store.save(old)
        try store.save(new)
        XCTAssertEqual(store.list().map(\.name), ["new", "old"])
        old.updatedAt = Date(timeIntervalSince1970: 300)
        old.name = "old, edited"
        try store.save(old)
        XCTAssertEqual(store.list().map(\.name), ["old, edited", "new"])
    }

    func testDelete() throws {
        let store = SessionStore(directory: TestSupport.tempDir())
        let s = session(name: "x", updated: 1)
        try store.save(s)
        try store.delete(id: s.id)
        XCTAssertTrue(store.list().isEmpty)
        XCTAssertNoThrow(try store.delete(id: s.id))
    }

    func testUnreadableFilesAndMissingFolderAreIgnored() throws {
        let dir = TestSupport.tempDir()
        let store = SessionStore(directory: dir)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("broken.json"))
        try store.save(session(name: "good", updated: 1))
        XCTAssertEqual(store.list().map(\.name), ["good"])
        XCTAssertTrue(SessionStore(directory: dir.appendingPathComponent("missing")).list().isEmpty)
    }
}
