import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Explicit local project memory ownership")
struct ExplicitProjectMemoryOwnershipTests {
    @Test("Only the exact saved project chat prepares memory; same-handle reset invalidates the ticket")
    func exactOwnerAndReset() throws {
        let db = DatabaseManager.createInMemory()
        let root = "/synthetic/mycoder-remember-owner"
        let chat = "fixture-chat"
        let project = "owner-project"

        func seed() throws {
            try db.insertProject(id: project, name: "Owner", path: root)
            try db.insertProject(id: "foreign-project", name: "Other", path: "/synthetic/foreign")
            try db.insertSession(id: chat, projectId: project, title: "Fixture", directory: root)
        }
        try seed()
        let generation = try #require(db.startupReadReceipt)
        let initial = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let own = try #require(ExplicitProjectMemoryScope(
            sessionID: chat, sessionDirectory: root, projectID: project, projectRoot: root))
        let foreign = try #require(ExplicitProjectMemoryScope(
            sessionID: chat, sessionDirectory: root, projectID: "foreign-project", projectRoot: root))
        let wrongDirectory = try #require(ExplicitProjectMemoryScope(
            sessionID: chat, sessionDirectory: root + "/other", projectID: project, projectRoot: root))
        let note = ProjectMemoryChunk(id: "fixture", projectID: root, kind: "fact", text: "Use one label.",
                                      files: [], tags: [], createdAt: 1, updatedAt: 1)
        #expect(try db.saveExplicitProjectMemory(note, scope: foreign, expectedStorage: initial) == nil)
        #expect(try db.saveExplicitProjectMemory(note, scope: wrongDirectory, expectedStorage: initial) == nil)
        #expect(db.localCommandStorageStamp(expectedGeneration: generation) == initial)

        let saved = try db.saveExplicitProjectMemory(note, scope: own, expectedStorage: initial)
        let written = try #require(saved)
        #expect(written.generation == generation)
        #expect(written != initial)
        let connection = try #require(db.db)
        let store = ProjectMemoryStore(db: connection,
            prefix: ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root))
        #expect(try store.all() == [note])

        var changed = note
        changed.text = "A stale ticket must not change this."
        changed.updatedAt = 2
        #expect(try db.saveExplicitProjectMemory(changed, scope: own, expectedStorage: initial) == nil)

        try db.reset() // This database exists only in memory.
        try seed()
        #expect(db.db === connection)
        let current = try #require(db.startupReadReceipt)
        #expect(current != generation)
        #expect(db.localCommandStorageStamp(expectedGeneration: generation) == nil)
        #expect(db.localCommandStorageStamp(expectedGeneration: current) != written)
        #expect(try db.saveExplicitProjectMemory(changed, scope: own, expectedStorage: written) == nil)
        #expect(try store.all() == [note])
    }
}
