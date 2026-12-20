import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Projectless binding requires the persisted standalone owner")
struct SessionProjectBindingOwnerTests {
    private let standalone = ChatSession.standaloneProjectKey
    private let origin = "owner-fixture-chat"
    private let first = "/fixture-owner-won"
    private let staleChoice = "/fixture-owner-stale"

    @Test func earlierBindingRemainsAuthoritativeWhenOldPickerTriesToRegisterAnotherProject() throws {
        let db = try fixture()
        let established = try db.bindSessionToProject(
            sessionId: origin, projectId: first, directory: first, projectNameIfMissing: "Earlier"
        )
        #expect(established == .registeredAndBound)
        let earlierRow = try #require(db.getSessionsByProject(projectId: first).first)
        let stale = try db.bindSessionToProject(
            sessionId: origin, projectId: staleChoice, directory: staleChoice, projectNameIfMissing: "Late",
            expectedStoredProjectID: standalone
        )
        #expect(stale == nil)
        #expect(try db.sessionRoute(sessionId: origin) == first)
        #expect(try !db.getAllProjects().contains { $0.id == staleChoice })
        let preserved = try #require(db.getSessionsByProject(projectId: first).first)
        #expect(preserved.id == earlierRow.id && preserved.directory == earlierRow.directory)
        #expect(preserved.updatedAt == earlierRow.updatedAt)

        let intentional = try db.bindSessionToProject(
            sessionId: origin, projectId: staleChoice, directory: staleChoice, projectNameIfMissing: "Intentional"
        )
        #expect(intentional == .registeredAndBound)
        #expect(try db.sessionRoute(sessionId: origin) == staleChoice)
    }

    @Test func freshStandaloneOwnerStillRegistersAndRoutes() throws {
        let db = try fixture()
        let result = try db.bindSessionToProject(
            sessionId: origin, projectId: first, directory: first, projectNameIfMissing: "Approved",
            expectedStoredProjectID: standalone
        )
        #expect(result == .registeredAndBound)
        #expect(try db.sessionRoute(sessionId: origin) == first)
        let row = try #require(db.getSessionsByProject(projectId: first).first)
        #expect(row.id == origin && row.directory == first && row.modelId == "fixture-model")
    }

    @Test func aSameTransactionOwnerChangeCannotLeaveARegisteredProjectOrRoute() throws {
        let db = try fixture()
        let sql = try #require(db.db)
        try sql.execute("""
            CREATE TRIGGER owner_changed_during_registration AFTER INSERT ON projects BEGIN
                UPDATE sessions SET project_id = new.id WHERE id = 'owner-fixture-chat';
            END;
            """)
        #expect(throws: (any Error).self) {
            try db.bindSessionToProject(
                sessionId: origin, projectId: staleChoice, directory: staleChoice, projectNameIfMissing: "Rejected",
                expectedStoredProjectID: standalone
            )
        }
        #expect(try !db.getAllProjects().contains { $0.id == staleChoice })
        #expect(try db.sessionRoute(sessionId: origin) == nil)
        #expect(try db.getSessionsByProject(projectId: standalone).first?.id == origin)
    }

    private func fixture() throws -> DatabaseManager {
        let db = DatabaseManager(inMemory: true)
        let connection = try #require(db.db)
        try connection.execute("PRAGMA foreign_keys=ON")
        try db.insertProject(id: standalone, name: "Synthetic standalone", path: standalone)
        try db.insertSession(id: origin, projectId: standalone, title: "Origin", directory: standalone,
                             modelId: "fixture-model", providerId: "fixture-provider")
        return db
    }
}
