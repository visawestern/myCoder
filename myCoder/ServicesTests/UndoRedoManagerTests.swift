import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderStorageTestSupport

/// `UndoRedoManager` через инъецированные in-memory БД и scratch-каталог
/// снимков: реальная логика undo/redo без ~/.mycoder и без синглтонов.
@Suite("UndoRedoManager — in-memory")
struct UndoRedoManagerTests {

    private func makeManager() throws -> (UndoRedoManager, DatabaseManager, URL) {
        let root = try TestDatabaseScratch.directory("undo")
        let db = DatabaseManager(inMemory: true)
        let snapshots = FileSnapshotManager(snapshotsBasePath: root.appendingPathComponent("snaps").path)
        return (UndoRedoManager(db: db, snapshotManager: snapshots), db, root)
    }

    private func insertUndoRow(_ db: DatabaseManager, id: String, session: String,
                               snapshot: String, path: String, canUndo: Bool = true) throws {
        try db.exec("""
            INSERT OR REPLACE INTO undo_stack (id, session_id, action_type, target_path, snapshot_id, created_at, can_undo)
            VALUES ('\(id)', '\(session)', 'edit', '\(path)', '\(snapshot)', 1000, \(canUndo ? 1 : 0))
            """)
    }

    @Test("undo: нет записи — false")
    func undoEmpty() throws {
        let (mgr, _, _) = try makeManager()
        #expect(try mgr.undo(sessionId: "none") == false)
    }

    @Test("undo: восстанавливает файл и помечает запись can_undo=0")
    func undoRestoresAndMarks() throws {
        let (mgr, db, root) = try makeManager()
        let file = root.appendingPathComponent("target.txt")
        try "original".write(to: file, atomically: true, encoding: .utf8)
        let snapshots = FileSnapshotManager(snapshotsBasePath: root.appendingPathComponent("snaps").path)
        let sid = try snapshots.snapshotFile(at: file.path, operation: "edit", sessionId: "s1")
        try insertUndoRow(db, id: "u1", session: "s1", snapshot: sid, path: file.path)

        try "changed".write(to: file, atomically: true, encoding: .utf8)
        #expect(try mgr.undo(sessionId: "s1") == true)
        #expect(try String(contentsOf: file, encoding: .utf8) == "original")
        // Повторный undo не находит активной записи.
        #expect(try mgr.undo(sessionId: "s1") == false)
    }

    @Test("undo: пропускает уже отменённые записи (can_undo=0)")
    func undoSkipsDisabled() throws {
        let (mgr, db, _) = try makeManager()
        try insertUndoRow(db, id: "u1", session: "s1", snapshot: "missing", path: "/tmp/x", canUndo: false)
        #expect(try mgr.undo(sessionId: "s1") == false)
    }

    @Test("undo: malformed snapshot row is ignored without consuming another session")
    func undoSkipsMalformedSnapshot() throws {
        let (mgr, db, root) = try makeManager()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("target.txt")
        try "original".write(to: file, atomically: true, encoding: .utf8)
        try mgr.executeWithUndo(operation: "edit", filePath: file.path, sessionId: "other") {
            try "changed".write(to: file, atomically: true, encoding: .utf8)
        }
        try db.exec("""
            INSERT INTO undo_stack (id, session_id, action_type, target_path, snapshot_id, created_at, can_undo)
            VALUES ('malformed', 'selected', 'edit', 'unused', NULL, 1000, 1)
        """)

        #expect(try mgr.undo(sessionId: "selected") == false)
        #expect(try String(contentsOf: file, encoding: .utf8) == "changed")
        let status = try db.query("SELECT can_undo FROM undo_stack WHERE id = 'malformed'")
        #expect(status.first?.first as? Int64 == 1)
        #expect(try mgr.undo(sessionId: "other") == true)
        #expect(try String(contentsOf: file, encoding: .utf8) == "original")
    }

    @Test("executeWithUndo: успех пишет запись, ошибка — удаляет snapshot")
    func executeWithUndoPaths() throws {
        let (mgr, db, root) = try makeManager()
        let file = root.appendingPathComponent("target.txt")
        try "original".write(to: file, atomically: true, encoding: .utf8)

        try mgr.executeWithUndo(operation: "edit", filePath: file.path, sessionId: "s1") {}
        let rows = try db.query("SELECT id FROM undo_stack WHERE session_id = 's1'")
        #expect(rows.count == 1)

        enum TestError: Error { case boom }
        #expect(throws: TestError.self) {
            try mgr.executeWithUndo(operation: "edit", filePath: file.path, sessionId: "s2") {
                throw TestError.boom
            }
        }
        let failedRows = try db.query("SELECT id FROM undo_stack WHERE session_id = 's2'")
        #expect(failedRows.isEmpty)
    }

    @Test("history/cleanUp: работают на изолированном хранилище")
    func historyAndCleanup() throws {
        let (mgr, _, _) = try makeManager()
        #expect(mgr.history(sessionId: "s1").isEmpty)
        mgr.cleanUp() // no-op, без падения
    }
}
