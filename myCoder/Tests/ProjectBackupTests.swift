import Testing
import Foundation
@testable import myCoder

/// Project backup (plan Раздел 8 п.29/п.30): export the project's .mycoder
/// data directory (project.db + snapshots) to a single .zip archive and
/// restore it back. Pure planning logic is tested here; the zip itself is
/// produced by the platform `ditto` tool (never a stub).
@MainActor
@Suite("Project backup export/import (plan Раздел 8 п.29/п.30)")
struct ProjectBackupTests {

    @Test func planListsOnlyDataInsideProject() {
        let plan = ProjectBackupLogic.plan(projectPath: "/Users/x/Projects/MyApp")
        #expect(plan.sourceDir.path.hasSuffix("/Projects/MyApp/.mycoder"))
        #expect(plan.archiveName == "MyApp-mycoder-backup.zip")
        // User files must never be swept into the archive — only .mycoder.
        #expect(!plan.sourceDir.path.hasSuffix("/MyApp"))
        #expect(plan.sourceDir.path.hasSuffix("/MyApp/.mycoder"))
    }

    @Test func planUsesProjectFolderNameForArchive() {
        let plan = ProjectBackupLogic.plan(projectPath: "/deep/nested/path/Folder Name")
        #expect(plan.archiveName == "Folder Name-mycoder-backup.zip")
    }

    @Test func exportAndImportRoundTrip() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("pbackup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let projectDir = home.appendingPathComponent("Proj", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        // Seed a real per-project DB with content.
        let db = try TestDatabaseScratch.manager(forProjectPath: projectDir.path)
        try db.insertSession(id: "s1", title: "Backup session", directory: projectDir.path)
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "hello", isFinished: true)

        // Add a snapshot file inside .mycoder/snapshots/.
        let snapDir = ProjectDatabaseLocator.snapshotsDir(projectPath: projectDir.path)
        try FileManager.default.createDirectory(at: snapDir, withIntermediateDirectories: true)
        let snapFile = snapDir.appendingPathComponent("snap-1.json")
        try "{\"change\":\"x\"}".write(to: snapFile, atomically: true, encoding: .utf8)

        // Export.
        let archiveURL = home.appendingPathComponent("backup.zip")
        let scratchHome = TestDatabaseScratch.home(forProjectPath: projectDir.path)
        let exportResult = ProjectBackupLogic.export(projectPath: projectDir.path, to: archiveURL, homeDirectory: scratchHome)
        #expect(exportResult == true, "export failed")
        #expect(FileManager.default.fileExists(atPath: archiveURL.path))

        // Now delete the project data and restore from the archive.
        try? FileManager.default.removeItem(at: ProjectDatabaseLocator.projectMimoDir(projectPath: projectDir.path))
        #expect(!FileManager.default.fileExists(atPath: snapFile.path))

        let importResult = ProjectBackupLogic.importBackup(from: archiveURL, projectPath: projectDir.path, homeDirectory: scratchHome)
        #expect(importResult == true, "import failed")

        // project.db and snapshots must be back.
        #expect(FileManager.default.fileExists(atPath: snapFile.path))
        let restoredDB = try TestDatabaseScratch.manager(forProjectPath: projectDir.path)
        let count = try restoredDB.sessionCount()
        #expect(count >= 1)
    }

    @Test func exportMissingProjectReturnsFalse() {
        let archiveURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-backup-\(UUID().uuidString).zip")
        let result = ProjectBackupLogic.export(
            projectPath: "/definitely/missing/\(UUID().uuidString)",
            to: archiveURL
        )
        #expect(result == false)
    }

    @Test func backupRestoresChatsAfterNamespaceLoss() throws {
        let base = try TestDatabaseScratch.directory("backup-ns")
        let projectDir = base.appendingPathComponent("Proj", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        defer { TestDatabaseScratch.cleanup(projectDir) }

        let home = TestDatabaseScratch.home(forProjectPath: projectDir.path)
        let db = try TestDatabaseScratch.manager(forProjectPath: projectDir.path, home: home)
        try db.insertSession(id: "s1", title: "Chats session", directory: projectDir.path)
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "hello", isFinished: true)

        let archiveURL = base.appendingPathComponent("backup.zip")
        #expect(ProjectBackupLogic.export(projectPath: projectDir.path, to: archiveURL, homeDirectory: home))

        // Потеря namespace в глобальной базе (чаты живут там, не в .mycoder/).
        try ProjectNamespaceTransfer.dropNamespace(db)
        ProjectDatabaseManager.evictProject(projectPath: projectDir.path)
        #expect(try TestDatabaseScratch.manager(forProjectPath: projectDir.path, home: home).sessionCount() == 0)

        #expect(ProjectBackupLogic.importBackup(from: archiveURL, projectPath: projectDir.path, homeDirectory: home))
        let restored = try TestDatabaseScratch.manager(forProjectPath: projectDir.path, home: home)
        #expect(try restored.sessionCount() == 1)
        #expect(try restored.countMessages(sessionId: "s1") == 1)
    }
}
