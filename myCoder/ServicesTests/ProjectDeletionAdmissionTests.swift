import Foundation
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderServices

/// The real alert's pure admission state and actual storage executor, using
/// only a synthetic temporary database. No AppState, NSAlert or window focus.
@MainActor
@Suite("Project delete alert admission")
struct ProjectDeletionAdmissionTests {
    @Test("No and dismissal never dispatch; stale callbacks cannot approve another presentation")
    func explicitYesOnly() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("r02-alert-\(UUID())")
        let home = base.appendingPathComponent("app-data")
        let first = base.appendingPathComponent("A/MyApp")
        let second = base.appendingPathComponent("B/MyApp")
        defer {
            for project in [first, second] {
                ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: home)
            }
            try? FileManager.default.removeItem(at: base)
        }
        let dbURL = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = DatabaseManager(preparingAt: dbURL)
        let entryA = try insert(first, session: "chat-A", database: database, home: home)
        let entryB = try insert(second, session: "chat-B", database: database, home: home)
        var admission = ProjectDeletionAdmission()

        let firstAValue = try admission.request(entryA, database: database, homeDirectory: home)
        let firstA = try #require(firstAValue)
        #expect(firstA.target.path.utf8.elementsEqual(entryA.path.utf8))
        #expect(admission.isCurrent(firstA))
        let secondWhilePending = try admission.request(entryB, database: database, homeDirectory: home)
        #expect(secondWhilePending == nil)
        #expect(admission.resolve(firstA, decision: .no) == nil)
        #expect(admission.pending == nil)
        #expect(admission.resolve(firstA, decision: .yes) == nil)

        let shownBValue = try admission.request(entryB, database: database, homeDirectory: home)
        let shownB = try #require(shownBValue)
        #expect(admission.resolve(firstA, decision: .yes) == nil)
        #expect(admission.resolve(firstA, decision: .dismiss) == nil)
        #expect(admission.isCurrent(shownB))
        #expect(admission.resolve(shownB, decision: .dismiss) == nil)
        #expect(admission.resolve(shownB, decision: .yes) == nil)
        #expect(admission.pending == nil)
        #expect(Set(try database.getAllProjects().map(\.id)) == Set([entryA.id, entryB.id]))
        #expect(try ProjectAutoBackupLogic.listDeletedBackups(homeDirectory: home).isEmpty)

        let currentAValue = try admission.request(entryA, database: database, homeDirectory: home)
        let currentA = try #require(currentAValue)
        #expect(!admission.isCurrent(firstA))
        #expect(admission.resolve(firstA, decision: .no) == nil)
        #expect(admission.resolve(shownB, decision: .yes) == nil)
        #expect(admission.isCurrent(currentA))

        // Re-creating A while its own Yes is pending must refuse its old storage
        // authority even though the presented path/ID is byte-for-byte identical.
        try database.replaceProjectRegistry([])
        try database.insertProject(id: entryA.id, name: entryA.name, path: entryA.path)
        try database.insertProject(id: entryB.id, name: entryB.name, path: entryB.path)
        let staleTargetValue = admission.resolve(currentA, decision: .yes)
        let staleTarget = try #require(staleTargetValue)
        guard case .failed = ProjectDeletionExecutor.execute(target: staleTarget, database: database) else {
            Issue.record("Stale alert authorized a re-created project")
            return
        }
        #expect(try ProjectAutoBackupLogic.listDeletedBackups(homeDirectory: home).isEmpty)

        let currentBValue = try admission.request(entryB, database: database, homeDirectory: home)
        let currentB = try #require(currentBValue)
        #expect(admission.resolve(shownB, decision: .yes) == nil)
        let targetValue = admission.resolve(currentB, decision: .yes)
        let target = try #require(targetValue)
        #expect(target.path.utf8.elementsEqual(entryB.path.utf8))
        #expect(admission.pending == nil)
        #expect(admission.resolve(currentB, decision: .yes) == nil)
        #expect(ProjectDeletionExecutor.execute(target: target, database: database) == .completed)
        #expect(try database.getAllProjects().map(\.id) == [entryA.id])
        #expect(ProjectDatabaseManager.hasExistingDatabase(projectPath: first.path, homeDirectory: home))
        #expect(!ProjectDatabaseManager.hasExistingDatabase(projectPath: second.path, homeDirectory: home))
        #expect(try ProjectAutoBackupLogic.listDeletedBackups(homeDirectory: home).count == 1)
        for (entry, path, session) in [(entryA, first, "chat-A"), (entryB, second, "chat-B")] {
            #expect(try database.getSessionsByProject(projectId: entry.id).map(\.id) == [session])
            #expect(try database.getMessagesBySession(sessionId: session).map(\.content) == [session])
            #expect(try Data(contentsOf: path.appendingPathComponent(".mycoder/user-file")) == Data(session.utf8))
        }
    }

    private func insert(
        _ path: URL, session: String, database: DatabaseManager, home: URL
    ) throws -> ProjectRegistryEntry {
        let hidden = path.appendingPathComponent(".mycoder")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try Data(session.utf8).write(to: hidden.appendingPathComponent("user-file"))
        let entry = ProjectRegistryEntry(path: path.path)
        try database.insertProject(id: entry.id, name: entry.name, path: entry.path)
        try database.insertSession(id: session, projectId: entry.id, title: "Fixture", directory: entry.path)
        try database.insertMessage(id: session + "-message", sessionId: session, role: "user", content: session)
        _ = try ProjectDatabaseManager.manager(forProjectPath: entry.path, homeDirectory: home)
        return entry
    }
}
