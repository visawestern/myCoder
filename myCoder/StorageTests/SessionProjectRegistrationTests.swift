import Testing
import SQLite
@testable import MyCoderStorage

@Suite("Register a project and bind its chat together")
struct SessionProjectRegistrationTests {
    private let old = "/fixture-storage-original"
    private let target = "/fixture-storage-target"
    private let chat = "fixture-chat"

    private func fixture() throws -> DatabaseManager {
        let db = DatabaseManager(inMemory: true)
        let connection = try #require(db.db)
        try connection.execute("PRAGMA foreign_keys=ON")
        try db.insertProject(id: old, name: "Original", path: old)
        try db.insertSession(id: chat, projectId: old, title: "Keep this chat", directory: old)
        try db.setSessionRoute(sessionId: chat, projectPath: old)
        try db.insertMessage(id: "history", sessionId: chat, role: "user", content: "Keep this history")
        return db
    }

    @Test("A rejected or ignored project insert leaves the previous owner and route",
          arguments: [false, true])
    func abortProjectRegistration(ignoreInsert: Bool) throws {
        let db = try fixture()
        let connection = try #require(db.db)
        let action = ignoreInsert ? "RAISE(IGNORE)" : "RAISE(ABORT, 'fixture rejects registration')"
        try connection.execute("""
            CREATE TRIGGER reject_fixture_project BEFORE INSERT ON projects
            BEGIN SELECT \(action); END;
            """)
        let result = DatabaseBridge(db: db).bindSessionToRegisteredProject(
            sessionId: chat, projectPath: target, projectName: "Target")
        #expect(result == nil)
        try expectOriginalOnly(db)
    }

    @Test("A failed route write rolls back new registration, owner and working directory")
    func rollbackNewProjectOnRouteFailure() throws {
        let db = try fixture()
        let connection = try #require(db.db)
        try connection.execute("""
            CREATE TRIGGER reject_fixture_route BEFORE INSERT ON session_routes
            BEGIN SELECT RAISE(ABORT, 'fixture rejects route'); END;
            """)
        let result = DatabaseBridge(db: db).bindSessionToRegisteredProject(
            sessionId: chat, projectPath: target, projectName: "Target")
        #expect(result == nil)
        try expectOriginalOnly(db)
    }

    @Test("Missing chat does not register a project or create a route")
    func absentChatLeavesRegistryUntouched() throws {
        let db = try fixture()
        let result = DatabaseBridge(db: db).bindSessionToRegisteredProject(
            sessionId: "missing", projectPath: target, projectName: "Target")
        let missingRoute = try db.sessionRoute(sessionId: "missing")
        #expect(result == nil)
        #expect(missingRoute == nil)
        try expectOriginalOnly(db)
    }

    @Test("Register once, keep the same chat and do not overwrite existing project metadata")
    func registerThenReuse() throws {
        let db = try fixture()
        let bridge = DatabaseBridge(db: db)
        let first = bridge.bindSessionToRegisteredProject(sessionId: chat, projectPath: target, projectName: "Target")
        let stableID = try db.getAllProjects().first { $0.id == target }?.stableId
        let second = bridge.bindSessionToRegisteredProject(sessionId: chat, projectPath: target, projectName: "Wrong")
        let project = try db.getAllProjects().first { $0.id == target }
        let directory = try db.getSessionDirectory(sessionId: chat)
        let route = try db.sessionRoute(sessionId: chat)
        let previous = try db.getSessionsByProject(projectId: old)
        let current = try db.getSessionsByProject(projectId: target)
        let messages = try db.getMessagesBySession(sessionId: chat).map(\.content)
        #expect(first == .registeredAndBound)
        #expect(second == .bound)
        #expect(stableID != nil)
        #expect(project?.stableId == stableID)
        #expect(project?.name == "Target")
        #expect(directory == target)
        #expect(route == target)
        #expect(previous.isEmpty)
        #expect(current.map(\.id) == [chat])
        #expect(messages == ["Keep this history"])
    }

    private func expectOriginalOnly(_ db: DatabaseManager) throws {
        let projects = try db.getAllProjects().map(\.id)
        let route = try db.sessionRoute(sessionId: chat)
        let directory = try db.getSessionDirectory(sessionId: chat)
        let owners = try db.getSessionsByProject(projectId: old).map(\.id)
        let messages = try db.getMessagesBySession(sessionId: chat).map(\.content)
        #expect(projects == [old])
        #expect(route == old)
        #expect(directory == old)
        #expect(owners == [chat])
        #expect(messages == ["Keep this history"])
    }
}
