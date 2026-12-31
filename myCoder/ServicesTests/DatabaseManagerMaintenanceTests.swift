import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Legacy database maintenance safety")
struct DatabaseManagerMaintenanceTests {
    @Test("negative archive age fails closed instead of archiving current sessions")
    func negativeArchiveAgeDoesNotArchiveCurrentSession() throws {
        let db = DatabaseManager.createInMemory()
        try db.insertSession(
            id: "session-1",
            projectId: "project-1",
            title: "Current",
            directory: "/tmp/project-1"
        )

        try db.archiveSessionsOlderThan(days: -1)

        let sessions = try db.getAllSessionsAcrossProjects()
        #expect(sessions.count == 1)
        #expect(sessions[0].isArchived == false)
    }

    @Test("negative delete age fails closed instead of deleting current sessions")
    func negativeDeleteAgeDoesNotDeleteCurrentSession() throws {
        let db = DatabaseManager.createInMemory()
        try db.insertSession(
            id: "session-2",
            projectId: "project-2",
            title: "Current",
            directory: "/tmp/project-2"
        )

        #expect(try db.deleteSessionsOlderThan(days: -1) == 0)
        #expect(try db.getAllSessionsAcrossProjects().count == 1)
    }

    @Test("session directory is readable by session id alone")
    func sessionDirectoryByID() throws {
        let db = DatabaseManager.createInMemory()
        try db.insertSession(
            id: "session-dir",
            projectId: "/tmp/project-dir",
            title: "Directory",
            directory: "/tmp/project-dir"
        )

        #expect(try db.getSessionDirectory(sessionId: "session-dir") == "/tmp/project-dir")
        #expect(try db.getSessionDirectory(sessionId: "missing") == nil)
    }

    @Test("rename reports affected rows and persists the new title")
    func renameSessionUpdatesTitle() throws {
        let db = DatabaseManager.createInMemory()
        try db.insertSession(
            id: "session-rename",
            projectId: "project-rename",
            title: "Old",
            directory: "/tmp/project-rename"
        )

        #expect(try db.updateSessionTitle(sessionId: "session-rename", title: "New") == 1)
        let stored = try db.getAllSessionsAcrossProjects().first { $0.id == "session-rename" }
        #expect(stored?.title == "New")
        #expect(try db.updateSessionTitle(sessionId: "missing", title: "X") == 0)
    }

    @Test("bulk delete removes messages/parts/routes with the session (F-R5-1)")
    func bulkDeleteRemovesDependents() throws {
        let db = DatabaseManager.createInMemory()
        try db.insertSession(id: "s1", projectId: "p1", title: "T", directory: "/tmp/p1")
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "hi")
        try db.insertMessagePart(id: "part1", messageId: "m1", type: "text", content: "hi", sequenceOrder: 0)
        let conn = try #require(db.db)
        try conn.run("INSERT INTO session_routes (session_id, project_path, updated_at) VALUES ('s1', '/tmp/p1', 1)")
        try conn.run("UPDATE sessions SET is_archived = 1 WHERE id = 's1'")

        #expect(try db.deleteArchivedSessions() == 1)
        #expect(try db.messageCount() == 0)
        #expect((try conn.scalar("SELECT COUNT(*) FROM message_parts") as? Int64) == 0)
        #expect((try conn.scalar("SELECT COUNT(*) FROM session_routes") as? Int64) == 0)
        #expect(try db.getAllSessionsAcrossProjects().isEmpty)
    }

    @Test("deleteSessionsOlderThan removes messages with the session (F-R5-1)")
    func deleteOlderRemovesDependents() throws {
        let db = DatabaseManager.createInMemory()
        try db.insertSession(id: "s2", projectId: "p2", title: "T", directory: "/tmp/p2")
        try db.insertMessage(id: "m2", sessionId: "s2", role: "user", content: "hi")
        let conn = try #require(db.db)
        try conn.run("UPDATE sessions SET updated_at = 0 WHERE id = 's2'")

        #expect(try db.deleteSessionsOlderThan(days: 1) == 1)
        #expect(try db.messageCount() == 0)
        #expect(try db.getAllSessionsAcrossProjects().isEmpty)
    }

    // MARK: - Migration shape (F-ET-10 / F-R5-6 / F-R5-24)

    private func columnNames(_ db: DatabaseManager, table: String) throws -> Set<String> {
        let conn = try #require(db.db)
        return try SQLiteSafeQuery.rows(conn.prepare("PRAGMA table_info(\(table))"))
            .compactMap { $0[1] as? String }.reduce(into: []) { $0.insert($1) }
    }

    /// Перестраивает sessions в старую (до-миграционную) форму и убирает
    /// stamps/session_routes — эмулирует файл базы от старой сборки.
    private func makeOldShape(_ db: DatabaseManager, stamp: Int?) throws {
        let conn = try #require(db.db)
        try RoutedSessionIncarnationSchema.dropForExplicitReset(on: conn)
        try conn.execute("DROP TABLE IF EXISTS sessions")
        try conn.execute("""
            CREATE TABLE sessions (
                id TEXT PRIMARY KEY, project_id TEXT, title TEXT,
                created_at INTEGER, updated_at INTEGER, directory TEXT,
                agent_mode TEXT, is_archived INTEGER, parent_session_id TEXT)
            """)
        try conn.execute("DROP TABLE IF EXISTS session_routes")
        try ProjectRemoteTargetSchema.dropForExplicitReset(on: conn)
        try conn.execute("DELETE FROM schema_version")
        if let stamp {
            try conn.run("INSERT INTO schema_version (version, migrated_at) VALUES (?, 1)", stamp)
        }
    }

    @Test("pre-stamp old-shape DB gains every later column and table (F-ET-10)")
    func preStampOldShapeUpgrades() throws {
        let db = DatabaseManager.createInMemory()
        try makeOldShape(db, stamp: nil)
        try db.runMigrationsIfNeeded()
        let columns = try columnNames(db, table: "sessions")
        #expect(columns.contains("session_goal"))
        #expect(columns.contains("draft_text"))
        #expect(columns.contains("subagent_status"))
        #expect(columns.contains("draft_attachments"))
        #expect(columns.contains("context_mode"))
        let projectColumns = try columnNames(db, table: "projects")
        #expect(projectColumns.contains("stable_id"))
        #expect(projectColumns.contains("archived_at"))
        #expect(projectColumns.contains("default_provider_id"))
        let conn = try #require(db.db)
        let routes = try conn.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='session_routes'") as? Int64
        #expect(routes == 1)
    }

    @Test("stamped v1 DB takes the sequential chain to latest (F-R5-6)")
    func stampedV1TakesChain() throws {
        let db = DatabaseManager.createInMemory()
        try makeOldShape(db, stamp: 1)
        try db.runMigrationsIfNeeded()
        let columns = try columnNames(db, table: "sessions")
        #expect(columns.contains("session_goal"))
        #expect(columns.contains("draft_text"))
        #expect(columns.contains("context_mode"))
        let conn = try #require(db.db)
        let version = try conn.scalar("SELECT MAX(version) FROM schema_version") as? Int64
        #expect(version == Int64(DatabaseManager.schemaVersion))
    }

    @Test("reset drops routes and expected tasks too (F-R5-24)")
    func resetDropsLaterTables() throws {
        let db = DatabaseManager.createInMemory()
        let conn = try #require(db.db)
        try conn.run("INSERT INTO session_routes (session_id, project_path, updated_at) VALUES ('s', '/tmp', 1)")
        let store = ExpectedTaskStore(bridge: DatabaseBridge(db: db), markInterrupted: false)
        store.add(ExpectedTask(sessionID: "s", text: "x"))
        try db.reset()
        #expect((try conn.scalar("SELECT COUNT(*) FROM session_routes") as? Int64) == 0)
        #expect((try conn.scalar("SELECT COUNT(*) FROM expected_tasks") as? Int64) == 0)
    }

    @Test("re-saving a message preserves created_at, row order and FTS (F-R5-2)")
    func resavePreservesOrder() throws {
        let db = DatabaseManager.createInMemory()
        try db.insertSession(id: "s1", projectId: "p1", title: "T", directory: "/tmp/p1")
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "alpha one")
        try db.insertMessage(id: "m2", sessionId: "s1", role: "user", content: "beta two")
        try db.insertMessage(id: "m3", sessionId: "s1", role: "user", content: "gamma three")
        let conn = try #require(db.db)
        try conn.run("UPDATE messages SET created_at = 1000")

        // Как MessageStore.update: пересохранение существующего id.
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "alpha edited")

        #expect(try db.getMessagesBySession(sessionId: "s1").map(\.id) == ["m1", "m2", "m3"])
        #expect((try conn.scalar("SELECT created_at FROM messages WHERE id = 'm1'") as? Int64) == 1000)
        #expect(try db.searchMessages(query: "edited") == ["m1"])
        #expect(try db.searchMessages(query: "alpha") == ["m1"])
    }
}
