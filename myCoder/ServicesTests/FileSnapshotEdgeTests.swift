import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderStorageTestSupport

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

    // MARK: - Error/failing branches (coverage 2026-11-24)

    @Test("restoreFromSnapshot: валидный JSON без filePath → invalidMetadata")
    func restoreMissingFilePath() throws {
        let (mgr, root) = try makeManager()
        let dir = root.appendingPathComponent("snap-meta", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "original".write(to: dir.appendingPathComponent("original"), atomically: true, encoding: .utf8)
        try #"{"timestamp":1}"# .write(to: dir.appendingPathComponent("metadata.json"),
                                        atomically: true, encoding: .utf8)
        #expect(throws: SnapshotError.invalidMetadata) {
            try mgr.restoreFromSnapshot(snapshotId: "snap-meta")
        }
    }

    @Test("restoreFromSnapshot: JSON не-объект → invalidMetadata")
    func restoreNonObjectMetadata() throws {
        let (mgr, root) = try makeManager()
        let dir = root.appendingPathComponent("snap-arr", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "original".write(to: dir.appendingPathComponent("original"), atomically: true, encoding: .utf8)
        try "[1,2,3]".write(to: dir.appendingPathComponent("metadata.json"),
                            atomically: true, encoding: .utf8)
        #expect(throws: SnapshotError.invalidMetadata) {
            try mgr.restoreFromSnapshot(snapshotId: "snap-arr")
        }
    }

    @Test("snapshotFile: несуществующий файл — id есть, original/meta не созданы")
    func snapshotMissingFile() throws {
        let (mgr, root) = try makeManager()
        let missing = root.appendingPathComponent("does-not-exist.txt")
        let sid = try mgr.snapshotFile(at: missing.path, operation: "edit", sessionId: "s1")
        #expect(!sid.isEmpty)
        let snapDir = root.appendingPathComponent(sid, isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: snapDir.appendingPathComponent("original").path))
        #expect(!FileManager.default.fileExists(atPath: snapDir.appendingPathComponent("metadata.json").path))
    }

    @Test("списки/размер на несуществующем base path — пусто без падения")
    func listsOnMissingBasePath() throws {
        let root = try TestDatabaseScratch.directory("snapshots-missing")
        let missing = root.appendingPathComponent("no-such-dir", isDirectory: true)
        let mgr = FileSnapshotManager(snapshotsBasePath: missing.path)
        // init создаёт каталог, но проверяем устойчивость после его удаления.
        try FileManager.default.removeItem(at: missing)
        #expect(mgr.listSnapshots().isEmpty)
        #expect(mgr.snapshotsSizeBytes() == 0)
        mgr.cleanOldSnapshots(maxAgeDays: 1) // no-op, без падения
    }
}
