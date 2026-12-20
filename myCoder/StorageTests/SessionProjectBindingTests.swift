import Testing
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("Atomic project binding")
struct SessionProjectBindingTests {
    private let old = "/fixture-storage-old"
    private let new = "/fixture-storage-new"
    private let session = "moving"
    private let neighbor = "unchanged"

    private func fixture() throws -> DatabaseManager {
        let db = DatabaseManager(inMemory: true)
        try db.insertProject(id: old, name: "Old", path: old)
        try db.insertProject(id: new, name: "New", path: new)
        for id in [session, neighbor] {
            try db.insertSession(id: id, projectId: old, title: id, directory: old)
            try db.setSessionRoute(sessionId: id, projectPath: old)
            try db.insertMessage(id: "message-" + id, sessionId: id, role: "user", content: id)
        }
        let connection = try #require(db.db)
        try connection.run("UPDATE sessions SET updated_at = 1 WHERE id = ?", session)
        return db
    }

    @Test("Rejected or ignored route write rolls back session owner, directory and timestamp",
          arguments: [false, true])
    func failedRouteLeavesBothRowsUnchanged(ignoresRoute: Bool) throws {
        let db = try fixture()
        let connection = try #require(db.db)
        let action = ignoresRoute ? "RAISE(IGNORE)" : "RAISE(ABORT, 'fixture route rejected')"
        try connection.execute("""
            CREATE TRIGGER reject_binding_route BEFORE INSERT ON session_routes
            WHEN NEW.session_id = 'moving' BEGIN SELECT \(action); END;
            """)
        let bridge = DatabaseBridge(db: db)
        let bound = bridge.bindSessionToProject(sessionId: session, projectId: new, directory: new + "/src")
        #expect(!bound)
        let owner = try connection.scalar("SELECT project_id FROM sessions WHERE id = ?", session) as? String
        let timestamp = try connection.scalar("SELECT updated_at FROM sessions WHERE id = ?", session) as? Int64
        #expect(owner == old)
        let directory = try db.getSessionDirectory(sessionId: session)
        #expect(directory == old)
        #expect(timestamp == 1)
        let route = try db.sessionRoute(sessionId: session)
        #expect(route == old)
    }

    @Test("Missing chat does not create a route")
    func noOrphanRoute() throws {
        let db = try fixture()
        let bridge = DatabaseBridge(db: db)
        let bound = bridge.bindSessionToProject(sessionId: "missing", projectId: new, directory: new)
        let route = try db.sessionRoute(sessionId: "missing")
        #expect(!bound)
        #expect(route == nil)
    }

    @Test("Successful bind moves only the requested chat and preserves history")
    func bothRowsCommitTogether() throws {
        let db = try fixture()
        let bridge = DatabaseBridge(db: db)
        #expect(bridge.bindSessionToProject(sessionId: session, projectId: new, directory: new + "/src"))
        #expect(try db.getSessionsByProject(projectId: new).map(\.id) == [session])
        #expect(try db.getSessionsByProject(projectId: old).map(\.id) == [neighbor])
        #expect(try db.getSessionDirectory(sessionId: session) == new + "/src")
        #expect(try db.sessionRoute(sessionId: session) == new)
        #expect(try db.sessionRoute(sessionId: neighbor) == old)
        #expect(try db.getMessagesBySession(sessionId: session).map(\.content) == [session])
        #expect(try db.getMessagesBySession(sessionId: neighbor).map(\.content) == [neighbor])
    }
}
