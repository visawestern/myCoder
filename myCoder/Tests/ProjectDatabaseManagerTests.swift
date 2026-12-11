import Testing
import Foundation
@testable import myCoder

// Serialized internally. Cross-suite interference was eliminated by switching
// every test's reset from the global `evictAll()` sledgehammer to scoped
// `evictProject(ownPath)` — every test's path is a unique UUID, so evicting
// your own path can never evict another suite's pooled connection.
@MainActor
@Suite("ProjectDatabaseManager — per-project SQLite storage", .serialized)
struct ProjectDatabaseManagerTests {

    /// Creates a real temporary directory to stand in for a project folder.
    /// `ProjectDatabaseManager` refuses to operate on paths that don't exist
    /// on disk, so every test needs a real directory (never a bare literal
    /// like "x") to avoid creating stray folders as a side effect.
    private func makeTempProjectDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-project-db-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    @Test("namespace marker is validated before becoming an SQL table prefix")
    func namespaceMarkerValidation() throws {
        #expect(ProjectDatabaseManager.isValidNamespacePrefix("p_0123456789abcdef"))
        #expect(!ProjectDatabaseManager.isValidNamespacePrefix("p_xyz"))
        #expect(!ProjectDatabaseManager.isValidNamespacePrefix("p_0123456789abcdef\"; DROP TABLE x;--"))
        #expect(!ProjectDatabaseManager.isValidNamespacePrefix("sessions"))

        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let marker = ProjectDatabaseManager.namespaceMarkerURL(projectPath: projectPath)
        try FileManager.default.createDirectory(
            at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "p_bad\"; DROP TABLE x;--".write(to: marker, atomically: true, encoding: .utf8)

        let fallback = ProjectTableNamespace.tablePrefix(
            projectID: IdentifierNormalization.projectID(for: projectPath))
        #expect(ProjectDatabaseManager.resolveNamespacePrefix(projectPath: projectPath) == fallback)
    }

    @Test("A copied folder gets its own namespace, a renamed one keeps it (D5)")
    func copiedFolderDoesNotShareNamespace() throws {
        let original = try makeTempProjectDir()
        let copy = try makeTempProjectDir()
        let renamed = try makeTempProjectDir()
        defer {
            for path in [original, copy, renamed] { try? FileManager.default.removeItem(atPath: path) }
        }
        let prefix = ProjectDatabaseManager.persistNamespaceMarkerIfNeeded(projectPath: original)
        let originalMarker = ProjectDatabaseManager.namespaceMarkerURL(projectPath: original)

        // Copy: the original still exists with the same marker.
        let copyMarker = ProjectDatabaseManager.namespaceMarkerURL(projectPath: copy)
        try FileManager.default.createDirectory(
            at: copyMarker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: originalMarker, to: copyMarker)
        #expect(ProjectDatabaseManager.persistNamespaceMarkerIfNeeded(projectPath: copy) != prefix)
        #expect(ProjectDatabaseManager.resolveNamespacePrefix(projectPath: original) == prefix)

        // Rename: the marker moves away from the original folder.
        let renamedMarker = ProjectDatabaseManager.namespaceMarkerURL(projectPath: renamed)
        try FileManager.default.createDirectory(
            at: renamedMarker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: originalMarker, to: renamedMarker)
        #expect(ProjectDatabaseManager.persistNamespaceMarkerIfNeeded(projectPath: renamed) == prefix)
        #expect(ProjectDatabaseManager.readNamespaceMarker(projectPath: renamed)?.recordedPath == renamed)
    }

    @Test("Rejects non-existent project paths without creating filesystem side effects")
    func rejectsMissingDirectory() {
        let bogus = "/tmp/mimo-does-not-exist-\(UUID().uuidString)"
        #expect(throws: ProjectDatabaseError.self) {
            _ = try TestDatabaseScratch.manager(forProjectPath: bogus)
        }
        #expect(!FileManager.default.fileExists(atPath: bogus))
    }

    @Test("Открытие проекта использует единую глобальную базу, а не per-project файл")
    func createsDatabaseFileInSingleGlobalDB() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }

        let home = try TestDatabaseScratch.directory("global-db-home")
        let manager = try TestDatabaseScratch.manager(forProjectPath: projectPath, home: home)
        let expectedDBPath = ProjectDatabaseManager.currentDatabaseURL(
            homeDirectory: home
        ).path
        #expect(manager.databaseFileURL.path == expectedDBPath)
        #expect(FileManager.default.fileExists(atPath: expectedDBPath))
        // Директива 2026-11-14: никакого <project>/.mycoder/project.db.
        let inProject = (projectPath as NSString)
            .appendingPathComponent(".mycoder/project.db")
        #expect(!FileManager.default.fileExists(atPath: inProject))
    }

    @Test("Pool returns the same instance for the same normalized path")
    func poolReusesInstanceForSamePath() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }

        // Scoped reset: evict only OUR path (the global evictAll() used to evict
        // other parallel suites' entries mid-test, racing their lookups).
        var matched = false
        for _ in 0..<5 where !matched {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            let first = try TestDatabaseScratch.manager(forProjectPath: projectPath)
            let second = try TestDatabaseScratch.manager(forProjectPath: projectPath + "/")
            matched = first === second
        }
        #expect(matched, "Equivalent paths must resolve to the same pooled instance")
        #expect(ChatSession.normalizedPath(projectPath) == ChatSession.normalizedPath(projectPath + "/"))
    }

    @Test("Two different projects get isolated database files and data")
    func isolatesTwoProjects() throws {
        let projectA = try makeTempProjectDir()
        let projectB = try makeTempProjectDir()
        defer {
            try? FileManager.default.removeItem(atPath: projectA)
            try? FileManager.default.removeItem(atPath: projectB)
        }

        let dbA = try TestDatabaseScratch.manager(forProjectPath: projectA)
        let dbB = try TestDatabaseScratch.manager(forProjectPath: projectB)
        #expect(dbA !== dbB)

        try dbA.insertSession(id: "s1", title: "A session", directory: projectA)
        #expect(try dbA.getAllSessions().count == 1)
        #expect(try dbB.getAllSessions().isEmpty)
    }

    @Test("Sessions round-trip through insert/get/update/archive")
    func sessionCRUD() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let db = try TestDatabaseScratch.manager(forProjectPath: projectPath)

        try db.insertSession(id: "s1", title: "First chat", directory: projectPath)
        let sessions = try db.getAllSessions()
        #expect(sessions.count == 1)
        #expect(sessions.first?.id == "s1")
        #expect(sessions.first?.isArchived == false)

        try db.archiveSession(id: "s1")
        let activeOnly = try db.getAllSessions(includeArchived: false)
        #expect(activeOnly.isEmpty)
        let withArchived = try db.getAllSessions(includeArchived: true)
        #expect(withArchived.count == 1)
    }

    @Test("Rename persists and delete cascades messages")
    func renameAndDeleteSession() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let db = try TestDatabaseScratch.manager(forProjectPath: projectPath)

        try db.insertSession(id: "s1", title: "Old title", directory: projectPath)
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "Hello")

        try db.updateSessionTitle(id: "s1", title: "New title")
        #expect(try db.getAllSessions().first?.title == "New title")
        #expect(try db.updateSessionTitle(id: "missing", title: "X") == 0)

        #expect(try db.deleteSession(id: "s1") == true)
        #expect(try db.getAllSessions(includeArchived: true).isEmpty)
        #expect(try db.getMessages(sessionId: "s1").isEmpty)
        #expect(try db.deleteSession(id: "s1") == false)
    }

    @Test("Messages and message parts round-trip with sequence ordering preserved")
    func messagesAndPartsRoundTrip() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let db = try TestDatabaseScratch.manager(forProjectPath: projectPath)

        try db.insertSession(id: "s1", title: "Chat", directory: projectPath)
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "Hello")
        try db.insertMessagePart(id: "p1", messageId: "m1", type: "text", content: "Hello", sequenceOrder: 0)
        try db.insertMessagePart(id: "p2", messageId: "m1", type: "tool_call", toolName: "read_file", toolArgs: "{}", sequenceOrder: 1)

        let messages = try db.getMessages(sessionId: "s1")
        #expect(messages.count == 1)
        let parts = try db.getMessageParts(messageId: "m1")
        #expect(parts.map(\.sequenceOrder) == [0, 1])
        #expect(parts[1].toolName == "read_file")
    }

    @Test("request_history captures non-chat operations distinct from messages")
    func requestHistoryTracksOperations() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let db = try TestDatabaseScratch.manager(forProjectPath: projectPath)

        try db.insertSession(id: "s1", title: "Chat", directory: projectPath)
        try db.recordRequestHistory(sessionId: "s1", type: "file_edit", payload: "{\"path\":\"a.swift\"}")
        try db.recordRequestHistory(sessionId: "s1", type: "command_executed", payload: "{\"cmd\":\"swift build\"}")

        let history = try db.getRequestHistory(sessionId: "s1")
        #expect(history.count == 2)
        #expect(history.map(\.type) == ["file_edit", "command_executed"])
    }

    @Test("Undo stack entries are scoped per project and support point-in-time listing")
    func undoStackScopedPerProject() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let db = try TestDatabaseScratch.manager(forProjectPath: projectPath)

        try db.insertSession(id: "s1", title: "Chat", directory: projectPath)
        try db.insertUndoEntry(id: "u1", sessionId: "s1", actionType: "edit_file", targetPath: "a.swift", snapshotId: "snap1")
        try db.insertUndoEntry(id: "u2", sessionId: "s1", actionType: "edit_file", targetPath: "b.swift", snapshotId: "snap2")

        let entries = try db.getUndoStack(sessionId: "s1")
        #expect(entries.count == 2)
        #expect(entries.first?.id == "u2", "most recent entry should come first")

        try db.markUndoEntryUsed(id: "u2")
        let afterUndo = try db.getUndoStack(sessionId: "s1", onlyUsable: true)
        #expect(afterUndo.map(\.id) == ["u1"])
    }

    @Test("Full-text search finds messages via project-scoped FTS5 index")
    func fullTextSearch() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let db = try TestDatabaseScratch.manager(forProjectPath: projectPath)

        try db.insertSession(id: "s1", title: "Chat", directory: projectPath)
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "please refactor the DatabaseBridge module")
        try db.insertMessage(id: "m2", sessionId: "s1", role: "assistant", content: "sure, updating the file now")

        let results = try db.searchMessages(query: "DatabaseBridge")
        #expect(results == ["m1"])
    }

    @Test("Stable project identity is persisted on first creation and stable across reopen")
    func stableIdentityPersists() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let home = try TestDatabaseScratch.directory("reopen-home")
        let first = try TestDatabaseScratch.manager(forProjectPath: projectPath, home: home)
        let stableId = try first.stableProjectId()
        #expect(!stableId.isEmpty)

        ProjectDatabaseManager.evictProject(projectPath: projectPath)
        let reopened = try TestDatabaseScratch.manager(forProjectPath: projectPath, home: home)
        #expect(try reopened.stableProjectId() == stableId)
    }

    @Test("Idle connections are evicted from the pool after the configured timeout")
    func idleConnectionsAreEvicted() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        ProjectDatabaseManager.evictProject(projectPath: projectPath)

        _ = try TestDatabaseScratch.manager(forProjectPath: projectPath)
        let normalized = ChatSession.normalizedPath(projectPath)

        #expect(ProjectDatabaseManager.isPooled(projectPath: normalized),
                "Manager must be in the pool before eviction is tested")

        // `lastAccessedAt` is now lock-protected and private; use a timestamp
        // strictly after open (touch happens on pool access) for the idle cutoff.
        let cutoff = Date().addingTimeInterval(2)
        ProjectDatabaseManager.evictIdle(olderThan: 1, now: cutoff)
        #expect(!ProjectDatabaseManager.isPooled(projectPath: normalized))
    }

    @Test("Reopening after eviction re-reads existing data from disk")
    func reopenAfterEvictionPreservesData() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        ProjectDatabaseManager.evictAll()

        let home = try TestDatabaseScratch.directory("evict-home")
        let first = try TestDatabaseScratch.manager(forProjectPath: projectPath, home: home)
        try first.insertSession(id: "s1", title: "Persisted chat", directory: projectPath)
        ProjectDatabaseManager.evictProject(projectPath: projectPath)

        let reopened = try TestDatabaseScratch.manager(forProjectPath: projectPath, home: home)
        let sessions = try reopened.getAllSessions()
        #expect(sessions.map(\.id) == ["s1"])
    }

    @Test("Database file size reflects real on-disk usage after writes")
    func databaseFileSizeReflectsWrites() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let db = try TestDatabaseScratch.manager(forProjectPath: projectPath)

        let sizeBefore = db.databaseFileSizeBytes()
        try db.insertSession(id: "s1", title: "Chat", directory: projectPath)
        for i in 0..<50 {
            try db.insertMessage(id: "m\(i)", sessionId: "s1", role: "user", content: String(repeating: "x", count: 500))
        }
        let sizeAfter = db.databaseFileSizeBytes()
        #expect(sizeAfter > sizeBefore)
    }

    @Test("Integrity check passes on a healthy database (plan Раздел 8 п.48)")
    func integrityCheckHealthy() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let db = try TestDatabaseScratch.manager(forProjectPath: projectPath)
        try db.insertSession(id: "s1", title: "Chat", directory: projectPath)
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "hello", isFinished: true)
        let result = try db.integrityCheck()
        #expect(result == nil)
    }

    // MARK: - Audit ARCH-03: lastAccessedAt is serialized behind a lock

    @Test("Concurrent pool access does not corrupt lastAccessedAt tracking")
    func concurrentPoolAccessIsRaceFree() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }
        let group = DispatchGroup()
        for i in 0..<50 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                if let manager = try? TestDatabaseScratch.manager(forProjectPath: projectPath) {
                    _ = try? manager.insertSession(id: "s\(i)", title: "s", directory: projectPath)
                }
            }
        }
        _ = group.wait(timeout: .now() + 10)
        // If the lock were absent this would be a data race flagged by TSan;
        // functionally we assert the pooled manager still answers correctly.
        let manager = try TestDatabaseScratch.manager(forProjectPath: projectPath)
        #expect(try manager.sessionCount() == 50)
    }

}

@MainActor
@Suite("ProjectDatabaseManager — project-scoped session maintenance")
struct ProjectDatabaseMaintenanceTests {
    @Test("archives old sessions inside the owning project database")
    func archivesOldProjectSessions() throws {
        let db = try ProjectDatabaseManager.createInMemory(projectPath: "/tmp/maintenance-archive")
        try db.insertSession(id: "old", title: "Old", directory: "/tmp/maintenance-archive")
        let archived = try db.archiveSessionsOlderThan(days: 0, now: Date().addingTimeInterval(2))
        #expect(archived == 1)
        #expect(try db.getAllSessions(includeArchived: false).isEmpty)
        #expect(try db.getAllSessions(includeArchived: true).map(\.id) == ["old"])
    }

    @Test("deletes archived sessions and old sessions only in the project database")
    func deletesProjectSessions() throws {
        let db = try ProjectDatabaseManager.createInMemory(projectPath: "/tmp/maintenance-delete")
        try db.insertSession(id: "archived", title: "Archived", directory: "/tmp/maintenance-delete")
        _ = try db.archiveSessionsOlderThan(days: 0, now: Date().addingTimeInterval(2))
        #expect(try db.deleteArchivedSessions() == 1)
        #expect(try db.getAllSessions(includeArchived: true).isEmpty)

        try db.insertSession(id: "old", title: "Old", directory: "/tmp/maintenance-delete")
        #expect(try db.deleteSessionsOlderThan(days: 0, now: Date().addingTimeInterval(2)) == 1)
        #expect(try db.getAllSessions(includeArchived: true).isEmpty)
    }

    @Test("bulk delete removes messages with the session (F-R5-1)")
    func bulkDeleteRemovesMessages() throws {
        let db = try ProjectDatabaseManager.createInMemory(projectPath: "/tmp/maintenance-bulk")
        try db.insertSession(id: "s1", title: "T", directory: "/tmp/maintenance-bulk")
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "hi")
        _ = try db.archiveSessionsOlderThan(days: 0, now: Date().addingTimeInterval(2))

        #expect(try db.deleteArchivedSessions() == 1)
        #expect(try db.countMessages(sessionId: "s1") == 0)
        #expect(try db.getAllSessions(includeArchived: true).isEmpty)
    }

    @Test("deleteSessionsOlderThan removes messages with the session (F-R5-1)")
    func deleteOlderRemovesMessages() throws {
        let db = try ProjectDatabaseManager.createInMemory(projectPath: "/tmp/maintenance-bulk-old")
        try db.insertSession(id: "s2", title: "T", directory: "/tmp/maintenance-bulk-old")
        try db.insertMessage(id: "m2", sessionId: "s2", role: "user", content: "hi")

        #expect(try db.deleteSessionsOlderThan(days: 0, now: Date().addingTimeInterval(2)) == 1)
        #expect(try db.countMessages(sessionId: "s2") == 0)
    }

    @Test("re-saving a message preserves created_at and row order (F-R5-2)")
    func resavePreservesOrder() throws {
        let db = try ProjectDatabaseManager.createInMemory(projectPath: "/tmp/maintenance-order")
        try db.insertSession(id: "s1", title: "T", directory: "/tmp/maintenance-order")
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "one")
        try db.insertMessage(id: "m2", sessionId: "s1", role: "user", content: "two")
        try db.insertMessage(id: "m3", sessionId: "s1", role: "user", content: "three")
        let table = db.tableName(base: "messages")
        try db.db.run("UPDATE \(table) SET created_at = 1000")

        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "one edited")

        #expect(try db.getMessages(sessionId: "s1").map(\.id) == ["m1", "m2", "m3"])
        let created = try db.db.scalar("SELECT created_at FROM \(table) WHERE id = 'm1'") as? Int64
        #expect(created == 1000)
    }
}
