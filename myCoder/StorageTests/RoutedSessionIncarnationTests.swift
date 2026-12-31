import Foundation
import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Permanent routed session incarnation")
struct RoutedSessionIncarnationTests {
    private final class Fixture {
        let db = DatabaseManager.createInMemory()
        let root = "/synthetic/routed-incarnation"
        let id = "synthetic-routed-session"
        let stable = "73F849AF-DF5B-4C60-BD7C-463D7AC3C49C"
        let controlRoot = "/synthetic/routed-incarnation-other"
        let controlID = "synthetic-routed-control"

        init() throws {
            let sql = try #require(db.db)
            // Simulate the predecessor prior to the separately planned v18
            // installation on this exclusively owned in-memory connection.
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try db.insertProject(id: root, name: "Original", path: root, stableId: stable)
            try db.insertProject(id: controlRoot, name: "Control", path: controlRoot)
            try createOriginal()
            try db.insertSession(id: controlID, projectId: controlRoot, title: "Control", directory: controlRoot)
            try db.setSessionRoute(sessionId: id, projectPath: root)
            try db.setSessionRoute(sessionId: controlID, projectPath: controlRoot)
            try sql.transaction(.immediate) { try RoutedSessionIncarnationSchema.installWithinMigration(on: sql) }
        }

        func createOriginal() throws {
            try db.insertSession(id: id, projectId: root, title: "Original", directory: root)
            let sql = try #require(db.db)
            try sql.run("UPDATE sessions SET rowid=41,created_at=101 WHERE id=? COLLATE BINARY", id)
        }

        func capture(_ sessionID: String, root: String) throws -> CapturedRoutedProjectRegistryWitness {
            let generation = try #require(db.startupReadReceipt)
            let scope = try db.readOrdinaryHistoryScope(sessionID: sessionID, expectedDirectory: root,
                expectedGeneration: generation)
            return try #require(try db.captureRoutedProjectRegistry(scope))
        }

        func token(_ sessionID: String) throws -> Int64 {
            let sql = try #require(db.db)
            return try #require(try sql.scalar(
                "SELECT incarnation FROM routed_session_incarnation WHERE session_id=CAST(? AS BLOB)",
                sessionID) as? Int64)
        }
    }

    private enum ABA: CaseIterable, Sendable {
        case deleteInsert, replaceWithRecursiveOff, ownerRoundTrip, projectRoundTrip
        case routeRoundTrip, routeDeleteReinsert, routeReplaceRecursiveOff
    }

    @Test("Identical IDs, rowid, creation and restored owner cannot revive a routed registry witness",
          arguments: ABA.allCases)
    private func exactABA(_ scenario: ABA) throws {
        let f = try Fixture(), sql = try #require(f.db.db)
        let original = try f.capture(f.id, root: f.root)
        let control = try f.capture(f.controlID, root: f.controlRoot)
        let incarnation = try f.token(f.id)
        switch scenario {
        case .deleteInsert:
            try sql.run("DELETE FROM sessions WHERE id=? COLLATE BINARY", f.id)
            try f.createOriginal()
        case .replaceWithRecursiveOff:
            try sql.execute("PRAGMA recursive_triggers=OFF")
            try sql.run("""
                INSERT OR REPLACE INTO sessions(rowid,id,project_id,title,created_at,updated_at,directory)
                VALUES(41,?,?, 'Original',101,101,?)
                """, f.id, f.root, f.root)
        case .ownerRoundTrip:
            try sql.run("UPDATE sessions SET project_id=?,directory=? WHERE id=?", f.controlRoot, f.controlRoot, f.id)
            try sql.run("UPDATE sessions SET project_id=?,directory=? WHERE id=?", f.root, f.root, f.id)
        case .projectRoundTrip:
            try sql.run("UPDATE projects SET stable_id='synthetic-intermediate' WHERE id=?", f.root)
            try sql.run("UPDATE projects SET stable_id=? WHERE id=?", f.stable, f.root)
        case .routeRoundTrip:
            try f.db.setSessionRoute(sessionId: f.id, projectPath: f.controlRoot)
            #expect(try !f.db.isRoutedProjectRegistryCurrent(original))
            try f.db.setSessionRoute(sessionId: f.id, projectPath: f.root)
        case .routeDeleteReinsert:
            try f.db.deleteSessionRoute(sessionId: f.id)
            try f.db.setSessionRoute(sessionId: f.id, projectPath: f.root)
        case .routeReplaceRecursiveOff:
            try sql.execute("PRAGMA recursive_triggers=OFF")
            try sql.run("INSERT OR REPLACE INTO session_routes(session_id,project_path,updated_at) VALUES(?,?,1)",
                f.id, f.controlRoot)
            try sql.run("INSERT OR REPLACE INTO session_routes(session_id,project_path,updated_at) VALUES(?,?,2)",
                f.id, f.root)
        }
        #expect(try sql.scalar("SELECT rowid FROM sessions WHERE id=?", f.id) as? Int64 == 41)
        #expect(try sql.scalar("SELECT created_at FROM sessions WHERE id=?", f.id) as? Int64 == 101)
        #expect(try f.token(f.id) > incarnation)
        #expect(try !f.db.isRoutedProjectRegistryCurrent(original))
        let replacement = try f.capture(f.id, root: f.root)
        #expect(replacement.owner == original.owner)
        #expect(replacement != original)
        #expect(try f.db.isRoutedProjectRegistryCurrent(replacement))
        #expect(try f.db.isRoutedProjectRegistryCurrent(control))
    }

    @Test("Normal history/draft/title writes and VACUUM do not remint persistent identity")
    func ordinaryWritesAndVacuum() throws {
        let f = try Fixture(), sql = try #require(f.db.db)
        let original = try f.capture(f.id, root: f.root)
        let before = try f.token(f.id)
        try sql.run("UPDATE sessions SET title='Renamed',updated_at=901,draft_text='Draft' WHERE id=?", f.id)
        try f.db.setSessionRoute(sessionId: f.id, projectPath: f.root)
        try sql.run("UPDATE session_routes SET updated_at=902 WHERE session_id=?", f.id)
        #expect(try f.db.bindSessionToProject(sessionId: f.id, projectId: f.root,
            directory: f.root, expectedStoredProjectID: f.root) == .bound)
        try f.db.insertMessage(id: "synthetic-new-human", sessionId: f.id, role: "user", content: "Synthetic")
        #expect(try f.db.isRoutedProjectRegistryCurrent(original))
        #expect(try f.token(f.id) == before)
        try sql.execute("VACUUM")
        #expect(try f.token(f.id) == before)
        let afterVacuum = try f.capture(f.id, root: f.root)
        #expect(try f.db.isRoutedProjectRegistryCurrent(afterVacuum))
        // A schema-cookie change may conservatively retire old receipts: the
        // persistent identity itself never depends on implicit table rowids.
    }

    @Test("Missing identity trigger never admits a new read witness or repairs schema")
    func missingTriggerDenies() throws {
        let f = try Fixture(), sql = try #require(f.db.db)
        let existing = try f.capture(f.id, root: f.root)
        try sql.execute("DROP TRIGGER routed_session_incarnation_insert")
        #expect(try !f.db.isRoutedProjectRegistryCurrent(existing))
        let generation = try #require(f.db.startupReadReceipt)
        let scope = try f.db.readOrdinaryHistoryScope(sessionID: f.id, expectedDirectory: f.root,
            expectedGeneration: generation)
        #expect(throws: RoutedSessionIncarnationSchema.Failure.self) {
            try f.db.captureRoutedProjectRegistry(scope)
        }
        #expect(try sql.scalar("""
            SELECT COUNT(*) FROM sqlite_schema WHERE name='routed_session_incarnation_insert'
            """) as? Int64 == 0)
    }
}
