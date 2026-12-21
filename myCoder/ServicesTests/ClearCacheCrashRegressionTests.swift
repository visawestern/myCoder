import XCTest
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Regression tests for the "Clear app cache" crash
/// (`myCoder-2026-08-05-220402.ips`: SIGILL in SQLite.swift
/// `FailableIterator.next()` → `DatabaseManager.sessionCountsByProject()`).
///
/// Root cause: `resetStorage(.appCacheOnly)` deleted `~/.mycoder/mycoder.db`
/// underneath the still-open `DatabaseManager.shared` connection. The orphaned
/// handle keeps running; a later `SELECT` can fail with a real SQLite error
/// (`disk I/O error` / `attempt to write a readonly database`) — but
/// SQLite.swift's `Statement.next()` is `try!`, so that error became a hard
/// process kill instead of a catchable throw.
///
/// These tests pin the two halves of the fix:
///  1. `SQLiteSafeQuery` steps statements with `failableNext()`, so an
///     error raised after a readable row *throws* instead of SIGILling.
///  2. The wipe-and-reopen recipe (drop the connection, delete the file +
///     sidecars, reopen) yields a working fresh database — which is what
///     `AppState.resetStorage` now does via `DatabaseManager.wipeAndReopen()`.
@MainActor
final class ClearCacheCrashRegressionTests: XCTestCase {

    private func makeSandbox() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clear-cache-crash-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Build the exact precondition of the crash report: a database (DELETE
    /// journal mode — the mode `DatabaseManager` actually uses) whose main
    /// file is removed underneath the still-open connection.
    private func makeOrphanedConnection(in dir: URL) throws -> Connection {
        let conn = try Connection(dir.appendingPathComponent("mycoder.db").path)
        try conn.execute("CREATE TABLE sessions (id TEXT, is_archived INTEGER)")
        try conn.execute("INSERT INTO sessions VALUES ('s1', 0)")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("mycoder.db"))
        return conn
    }

    func testOrphanedConnectionRejectsWrites() throws {
        let dir = makeSandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let conn = try makeOrphanedConnection(in: dir)

        // What `DatabaseManager.reset()` does after the file was deleted: the
        // DROP fails with "attempt to write a readonly database" — silently
        // swallowed by the `try?` in the resetStorage closure.
        XCTAssertThrowsError(try conn.execute("DROP TABLE sessions"))
    }

    func testSafeQueryPropagatesStepErrorAfterReadableRow() throws {
        let conn = try Connection(.inMemory)
        let query = "SELECT 1 UNION ALL SELECT abs(?)"

        // Unlinking a file need not invalidate cached SELECT pages. Instead,
        // bind the one integer whose absolute value exceeds SQLite's integer range.
        // Preparation and the first row succeed; advancing the cursor fails.
        let control = try conn.prepare(query, Int64.min)
        XCTAssertEqual(try control.failableNext()?[0] as? Int64, 1)
        XCTAssertThrowsError(try control.failableNext()) { error in
            XCTAssertTrue(String(describing: error).contains("integer overflow"))
        }

        let stmt = try conn.prepare(query, Int64.min)
        XCTAssertThrowsError(try SQLiteSafeQuery.rows(stmt)) { error in
            XCTAssertTrue(String(describing: error).contains("integer overflow"))
        }
    }

    func testWipeAndReopenRecipeYieldsWorkingDatabase() throws {
        let dir = makeSandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("mycoder.db").path
        var conn: Connection? = try Connection(path)
        try conn?.execute("CREATE TABLE sessions (id TEXT, is_archived INTEGER)")
        try conn?.execute("INSERT INTO sessions VALUES ('s1', 0)")
        try FileManager.default.removeItem(atPath: path)

        // Recovery recipe of `DatabaseManager.wipeAndReopen()`:
        // 1. drop the stale connection (deinit closes the orphaned handle),
        // 2. delete the file + sidecars,
        // 3. reopen a fresh empty database.
        conn = nil
        for suffix in ["", "-journal", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }

        let fresh = try Connection(path)
        try fresh.execute("CREATE TABLE sessions (id TEXT, is_archived INTEGER)")
        try fresh.execute("INSERT INTO sessions VALUES ('s1', 0)")
        XCTAssertEqual(try fresh.prepare("SELECT COUNT(*) FROM sessions").next()?[0] as? Int64, 1)
    }

    func testInMemoryWipeAndReopenKeepsWorking() throws {
        // End-to-end through the real DatabaseManager on the throwaway
        // in-memory database: disconnect + reopen must leave a usable DB.
        let manager = DatabaseManager(inMemory: true)
        try manager.wipeAndReopen()
        try manager.insertProject(id: "/tmp/wipe-reopen", name: "Wipe", path: "/tmp/wipe-reopen")
        XCTAssertEqual(try manager.getAllProjects().count, 1)
    }
}
