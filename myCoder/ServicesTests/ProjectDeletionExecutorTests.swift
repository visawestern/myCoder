import Foundation
import Testing
import MyCoderCore
import SQLite
@testable import MyCoderStorage
import MyCoderServices

@MainActor
@Suite("Project removal scoped to the selected application database")
struct ProjectDeletionExecutorTests {
    @Test("Cancel, confirm or roll back after writes; preserve chats and disk files", arguments: [0, 1, 2])
    func confirmsOneNamespace(action: Int) throws {
        let confirmed = action == 1
        let enteredTransaction = action != 0
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("r02-\(UUID())")
        let selected = base.appendingPathComponent("first/MyApp")
        let neighbor = base.appendingPathComponent("second/MyApp")
        let home = base.appendingPathComponent("home")
        let otherHome = base.appendingPathComponent("other-home")
        let hidden = selected.appendingPathComponent(".mycoder")
        defer {
            for (project, owner) in [(selected, home), (neighbor, home), (selected, otherHome)] {
                ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: owner)
            }
            try? FileManager.default.removeItem(at: base)
        }
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: neighbor, withIntermediateDirectories: true)
        let files = [selected.appendingPathComponent("README.md"), hidden.appendingPathComponent("user-file")]
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
        let before = try files.map { try Data(contentsOf: $0) }
        let database = try makeDatabase(home: home)
        let otherDatabase = try makeDatabase(home: otherHome)
        let target = try seed(selected, database: database, home: home, chat: "selected")
        let other = try seed(neighbor, database: database, home: home, chat: "neighbor")
        _ = try seed(selected, database: otherDatabase, home: otherHome, chat: "cross-home")

        let confirmation = try ProjectNamespaceTransfer.captureDeletionTarget(
            id: target.id, path: target.path, database: database, homeDirectory: home
        )
        let manager = try ProjectDatabaseManager.manager(forProjectPath: target.path, homeDirectory: home)
        let prefix = manager.tablePrefix
        let table = ProjectNamespaceTransfer.quotedIdentifier(prefix + "_project_metadata")
        let otherTable = ProjectNamespaceTransfer.quotedIdentifier(prefix + "Xnot_owned")
        try database.exec("CREATE TABLE \(otherTable)(value TEXT)")
        // A committed change after the alert opens must also be in the final backup.
        try manager.setMetadataValue("after-alert", forKey: "r02-proof")
        let independentWriter = try Connection(database.dbPath)
        independentWriter.busyTimeout = 0
        var calls = 0
        var writeWasBlocked = false
        let result = ProjectDeletionExecutor.execute(
            target: confirmation, database: database, shouldCancel: {
                calls += 1
                // First callback is outside the transaction; the next is under
                // the source writer lock, before the read-only backup snapshot.
                if enteredTransaction && calls == 2 {
                    do {
                        try independentWriter.run("UPDATE \(table) SET value = ? WHERE key = ?",
                                                  "unexpected", "r02-proof")
                    } catch {
                        writeWasBlocked = true
                    }
                }
                // The fourth callback happens after namespace DROP and registry DELETE,
                // but before the IMMEDIATE transaction commits.
                return action == 0 || (action == 2 && calls == 4)
            }
        )
        #expect(result == (confirmed ? .completed : .cancelled(completed: 0, total: 1)))
        #expect(Set(try database.getAllProjects().map(\.id)) == Set(confirmed ? [other.id] : [other.id, target.id]))
        #expect(ProjectDatabaseManager.hasExistingDatabase(projectPath: target.path, homeDirectory: home) == !confirmed)
        #expect(ProjectDatabaseManager.hasExistingDatabase(projectPath: target.path, homeDirectory: otherHome))
        #expect(ProjectDatabaseManager.hasExistingDatabase(projectPath: other.path, homeDirectory: home))
        #expect(try database.getSessionsByProject(projectId: target.id).map(\.id) == ["selected"])
        #expect(try database.getMessagesBySession(sessionId: "selected").map(\.content) == ["Selected chat body"])
        #expect(try database.getSessionsByProject(projectId: other.id).map(\.id) == ["neighbor"])
        #expect(try otherDatabase.getSessionsByProject(projectId: target.id).map(\.id) == ["cross-home"])
        #expect(try files.map { try Data(contentsOf: $0) } == before)
        #expect(try database.query("SELECT name FROM sqlite_master WHERE name = '\(prefix)Xnot_owned'").count == 1)
        if enteredTransaction { #expect(writeWasBlocked) }
        if !confirmed { #expect(try manager.metadataValue(forKey: "r02-proof") == "after-alert") }
        let receipts = try ProjectAutoBackupLogic.listDeletedBackups(homeDirectory: home)
        #expect(receipts.count == (enteredTransaction ? 1 : 0))
        #expect(try ProjectAutoBackupLogic.listDeletedBackups(homeDirectory: otherHome).isEmpty)
        if enteredTransaction {
            let original = try #require(ProjectAutoBackupLogic.listBackups(projectPath: target.path, homeDirectory: home).first)
            let receipt = try #require(receipts.first)
            #expect(try Data(contentsOf: original) == Data(contentsOf: receipt))
            let backup = try Connection(receipt.path, readonly: true)
            let snapshot = try backup.scalar("SELECT value FROM \(table) WHERE key = ?", "r02-proof") as? String
            #expect(snapshot == "after-alert")
            let outside = try backup.scalar("SELECT COUNT(*) FROM sqlite_master WHERE name = ?", prefix + "Xnot_owned") as? Int64
            #expect(outside == 0)
        }
        if action == 2 { #expect(calls == 4) }
        if confirmed {
            #expect(try ProjectNamespaceTransfer.isDeletedRegistrationStillAbsent(confirmation, database: database))
            let reopened = try makeDatabase(home: home)
            #expect(try !ProjectNamespaceTransfer.isDeletedRegistrationStillAbsent(confirmation, database: reopened))
            try database.insertProject(id: target.id, name: target.name, path: target.path)
            #expect(try !ProjectNamespaceTransfer.isDeletedRegistrationStillAbsent(confirmation, database: database))
            #expect(try database.getSessionsByProject(projectId: target.id).map(\.id) == ["selected"])
        }
    }

    @Test("Refuse a namespace with project tables but missing metadata")
    func rejectsIncompleteNamespace() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("r02-\(UUID())")
        let project = base.appendingPathComponent("project")
        let home = base.appendingPathComponent("home")
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let database = try makeDatabase(home: home)
        let entry = ProjectRegistryEntry(path: project.path)
        try database.insertProject(id: entry.id, name: entry.name, path: entry.path)
        try database.insertSession(id: "retained", projectId: entry.id, title: "Fixture", directory: entry.path)
        let prefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: ChatSession.normalizedPath(entry.path))
        let table = ProjectNamespaceTransfer.quotedIdentifier(prefix + "_partial")
        try database.exec("CREATE TABLE \(table)(value TEXT)")
        try database.exec("INSERT INTO \(table) VALUES ('retained')")
        #expect(throws: (any Error).self) {
            try ProjectNamespaceTransfer.captureDeletionTarget(
                id: entry.id, path: entry.path, database: database, homeDirectory: home
            )
        }
        #expect(try database.getAllProjects().map(\.id) == [entry.id])
        #expect(try database.getSessionsByProject(projectId: entry.id).map(\.id) == ["retained"])
        #expect(try database.query("SELECT value FROM \(table)").first?.first as? String == "retained")
        #expect(try ProjectAutoBackupLogic.listDeletedBackups(homeDirectory: home).isEmpty)
    }

    @Test("Reject a mismatched app home and relinked registry identity")
    func rejectsForeignOrStaleTarget() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("r02-\(UUID())")
        let project = base.appendingPathComponent("project")
        let home = base.appendingPathComponent("home")
        let wrongHome = base.appendingPathComponent("wrong-home")
        defer {
            ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: home)
            try? FileManager.default.removeItem(at: base)
        }
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let database = try makeDatabase(home: home)
        let entry = try seed(project, database: database, home: home, chat: "selected")
        #expect(throws: (any Error).self) {
            try ProjectNamespaceTransfer.captureDeletionTarget(
                id: entry.id, path: entry.path, database: database, homeDirectory: wrongHome
            )
        }
        let target = try ProjectNamespaceTransfer.captureDeletionTarget(
            id: entry.id, path: entry.path, database: database, homeDirectory: home
        )
        let reopened = try makeDatabase(home: home)
        guard case .failed = ProjectDeletionExecutor.execute(target: target, database: reopened) else {
            Issue.record("A different connection accepted the old target")
            return
        }
        // Simulate the row being removed and re-created with the same path while a confirmation was pending.
        try database.replaceProjectRegistry([])
        try database.insertProject(id: entry.id, name: entry.name, path: entry.path)
        guard case .failed = ProjectDeletionExecutor.execute(target: target, database: database) else {
            Issue.record("Recreated row was not rejected")
            return
        }
        #expect(try database.getAllProjects().map(\.id) == [entry.id])
        #expect(ProjectDatabaseManager.hasExistingDatabase(projectPath: entry.path, homeDirectory: home))
        #expect(try database.getSessionsByProject(projectId: entry.id).map(\.id) == ["selected"])
    }

    private func makeDatabase(home: URL) throws -> DatabaseManager {
        let url = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return DatabaseManager(preparingAt: url)
    }

    private func seed(_ project: URL, database: DatabaseManager, home: URL, chat: String) throws -> ProjectRegistryEntry {
        let entry = ProjectRegistryEntry(path: project.path)
        try database.insertProject(id: entry.id, name: entry.name, path: entry.path)
        try database.insertSession(id: chat, projectId: entry.id, title: "Fixture", directory: entry.path)
        try database.insertMessage(id: chat + "-message", sessionId: chat, role: "user", content: "Selected chat body")
        _ = try ProjectDatabaseManager.manager(forProjectPath: entry.path, homeDirectory: home)
        return entry
    }
}
