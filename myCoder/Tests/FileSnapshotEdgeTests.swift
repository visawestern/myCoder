import Foundation
import Testing
@testable import myCoder

/// Edge-ветви FileSnapshotManager (изолированный snapshotsBasePath) и
/// SnapshotError описания.
@Suite("FileSnapshot — edge-ветви")
struct FileSnapshotEdgeTests {

    private func makeManager() throws -> (FileSnapshotManager, URL) {
        let root = try TestDatabaseScratch.directory("snapshots")
        return (FileSnapshotManager(snapshotsBasePath: root.path), root)
    }

    @Test("SnapshotError: описания")
    func errorDescriptions() {
        #expect(SnapshotError.snapshotNotFound.errorDescription?.contains("Snapshot") == true)
        #expect(SnapshotError.invalidMetadata.errorDescription?.contains("metadata") == true)
    }

    @Test("restoreFromSnapshot: неизвестный id → throw")
    func restoreUnknown() throws {
        let (mgr, _) = try makeManager()
        #expect(throws: (any Error).self) { try mgr.restoreFromSnapshot(snapshotId: "no-such-snapshot") }
    }

    @Test("deleteSnapshot: неизвестный id — no-op; listSnapshots пусто")
    func deleteAndList() throws {
        let (mgr, _) = try makeManager()
        mgr.deleteSnapshot(snapshotId: "no-such")
        #expect(mgr.listSnapshots(sessionId: "s1").isEmpty)
        #expect(mgr.snapshotsSizeBytes() == 0)
    }

    @Test("snapshotFile + restore: round-trip")
    func snapshotRoundTrip() throws {
        let (mgr, root) = try makeManager()
        let file = root.appendingPathComponent("target.txt")
        try "original".write(to: file, atomically: true, encoding: .utf8)
        let sid = try mgr.snapshotFile(at: file.path, operation: "edit", sessionId: "s1")
        #expect(!sid.isEmpty)
        #expect(!mgr.listSnapshots(sessionId: "s1").isEmpty)
        try "changed".write(to: file, atomically: true, encoding: .utf8)
        try mgr.restoreFromSnapshot(snapshotId: sid)
        #expect(try String(contentsOf: file, encoding: .utf8) == "original")
    }
}
