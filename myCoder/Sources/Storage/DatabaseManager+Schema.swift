import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    // MARK: - Table Creation
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: создаёт все таблицы схемы, если их нет.
    /// - Dependencies: `db`, таблицы/колонки.
    func createTables(on db: Connection) throws {
        
        // Projects table
        try db.run(projects.create(ifNotExists: true) { t in
            t.column(projectId, primaryKey: true)
            t.column(projectName)
            t.column(projectPath, unique: true)
            t.column(projectCreatedAt)
            t.column(projectLastOpenedAt)
            t.column(projectGitRemote)
            t.column(projectGitBranch)
            t.column(projectIsPinned, defaultValue: false)
            t.column(projectColor)
            t.column(projectIcon)
            t.column(projectMetadata)
            t.column(projectDefaultAccessLevel)
            t.column(projectCustomInstructions)
            t.column(projectEnvVars)
            t.column(projectStableId)
            t.column(projectArchivedAt)
            t.column(projectDefaultProviderId)
            t.column(projectDefaultModelId)
        })
        
        // Sessions table
        try db.run(sessions.create(ifNotExists: true) { t in
            t.column(sessionId, primaryKey: true)
            t.column(sessionProjectId)
            t.column(sessionTitle)
            t.column(sessionCreatedAt)
            t.column(sessionUpdatedAt)
            t.column(sessionDirectory)
            t.column(sessionBranch)
            t.column(sessionAgentMode, defaultValue: "build")
            t.column(sessionModelId)
            t.column(sessionProviderId)
            t.column(sessionParentId)
            t.column(sessionIsArchived, defaultValue: false)
            t.column(sessionTokensUsed, defaultValue: 0)
            t.column(sessionCostUsd, defaultValue: 0.0)
            t.column(sessionActiveTimeSeconds, defaultValue: 0)
            t.column(sessionMetadata)
            t.column(sessionGoal)
            t.column(sessionDraftText)
            t.column(sessionDraftAttachments)
            t.column(sessionContextMode)
            t.column(sessionSubagentStatus)
            t.foreignKey(sessionProjectId, references: projects, projectId)
        })
        
        // Session routes table
        try db.run(sessionRoutes.create(ifNotExists: true) { t in
            t.column(sessionRouteSessionId, primaryKey: true)
            t.column(sessionRouteProjectPath)
            t.column(sessionRouteUpdatedAt)
        })

        // Expected tasks table (orchestrator intake of directives sent while
        // a turn is running). Cascade: deleting a chat removes its tasks.
        try db.run(expectedTasks.create(ifNotExists: true) { t in
            t.column(expectedTaskId, primaryKey: true)
            t.column(expectedTaskSessionId)
            t.column(expectedTaskText)
            t.column(expectedTaskFiles)
            t.column(expectedTaskImages)
            t.column(expectedTaskCreatedAt)
            t.column(expectedTaskStatus)
            t.column(expectedTaskDisposition)
            t.column(expectedTaskReason)
            t.column(expectedTaskTargetFiles)
            t.column(expectedTaskConflictFiles)
            t.column(expectedTaskChildSessionId)
            t.column(expectedTaskVerifySessionId)
            t.column(expectedTaskVerifyRequired, defaultValue: true)
            t.column(expectedTaskFinishedAt)
            t.column(expectedTaskDeferTrigger)
            t.foreignKey(expectedTaskSessionId, references: sessions, sessionId, delete: .cascade)
        })
        
        // Messages table
        try db.run(messages.create(ifNotExists: true) { t in
            t.column(messageId, primaryKey: true)
            t.column(messageSessionId)
            t.column(messageRole)
            t.column(messageContent)
            t.column(messageCreatedAt)
            t.column(messageModelId)
            t.column(messageProviderId)
            t.column(messagePromptTokens)
            t.column(messageCompletionTokens)
            t.column(messageCostUsd)
            t.column(messageReasoning)
            t.column(messageIsStreaming, defaultValue: false)
            t.column(messageIsFinished, defaultValue: true)
            t.column(messageParentMessageId)
            t.column(messageEditOfMessageId)
            t.column(messageMetadata)
            t.foreignKey(messageSessionId, references: sessions, sessionId, delete: .cascade)
        })
        
        // Message Parts table
        try Self.createPointTaskLog(on: db)
        try db.run(messageParts.create(ifNotExists: true) { t in
            t.column(partId, primaryKey: true)
            t.column(partMessageId)
            t.column(partType)
            t.column(partContent)
            t.column(partToolName)
            t.column(partToolArgs)
            t.column(partToolResult)
            t.column(partToolCallId)
            t.column(partSequenceOrder)
            t.foreignKey(partMessageId, references: messages, messageId, delete: .cascade)
        })
        
        // Tool Calls table
        try db.run(toolCalls.create(ifNotExists: true) { t in
            t.column(toolCallId, primaryKey: true)
            t.column(toolCallMessageId)
            t.column(toolCallName)
            t.column(toolCallArguments)
            t.column(toolCallResult)
            t.column(toolCallStatus)
            t.column(toolCallStartedAt)
            t.column(toolCallCompletedAt)
            t.column(toolCallErrorMessage)
            t.column(toolCallExecutionTimeMs)
            t.foreignKey(toolCallMessageId, references: messages, messageId, delete: .cascade)
        })
        
        // File Changes table
        try db.run(fileChanges.create(ifNotExists: true) { t in
            t.column(fileChangeId, primaryKey: true)
            t.column(fileChangeToolCallId)
            t.column(fileChangePath)
            t.column(fileChangeOperation)
            t.column(fileChangeContentBefore)
            t.column(fileChangeContentAfter)
            t.column(fileChangeDiff)
            t.column(fileChangeTimestamp)
            t.foreignKey(fileChangeToolCallId, references: toolCalls, toolCallId, delete: .cascade)
        })
        
        // Undo Stack table
        try db.run(undoStack.create(ifNotExists: true) { t in
            t.column(undoId, primaryKey: true)
            t.column(undoSessionId)
            t.column(undoActionType)
            t.column(undoTargetPath)
            t.column(undoSnapshotId)
            t.column(undoMetadata)
            t.column(undoCreatedAt)
            t.column(undoCanUndo, defaultValue: true)
            t.foreignKey(undoSessionId, references: sessions, sessionId, delete: .cascade)
        })
        
        // Providers table
        try db.run(providers.create(ifNotExists: true) { t in
            t.column(providerId, primaryKey: true)
            t.column(providerName)
            t.column(providerType)
            t.column(providerApiKeyStoreId)
            t.column(providerBaseUrl)
            t.column(providerIsEnabled, defaultValue: true)
            t.column(providerSupportsToolcall, defaultValue: true)
            t.column(providerSupportsAcp, defaultValue: false)
            t.column(providerIsOnline, defaultValue: false)
            t.column(providerLastHealthCheck)
            t.column(providerCreatedAt)
            t.column(providerMetadata)
        })
    }
    
    // MARK: - Index Creation
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: создаёт индексы для проектов и остальных таблиц.
    /// - Dependencies: `db`.
    func createIndexes(on db: Connection) throws {
        
        // Projects indexes
        try db.run(projects.createIndex(projectLastOpenedAt, ifNotExists: true))
        try db.run(projects.createIndex(projectIsPinned, ifNotExists: true))
        
        // Sessions indexes
        try db.run(sessions.createIndex(sessionProjectId, ifNotExists: true))
        try db.run(sessions.createIndex(sessionUpdatedAt, ifNotExists: true))
        try db.run(sessions.createIndex(sessionIsArchived, ifNotExists: true))
        try db.run(sessions.createIndex([sessionProjectId, sessionUpdatedAt], ifNotExists: true))
        
        // Messages indexes
        try db.run(messages.createIndex(messageSessionId, ifNotExists: true))
        try db.run(messages.createIndex(messageCreatedAt, ifNotExists: true))
        try db.run(messages.createIndex([messageSessionId, messageCreatedAt], ifNotExists: true))
        
        // Message Parts indexes
        try db.run(messageParts.createIndex(partMessageId, ifNotExists: true))
        try db.run(messageParts.createIndex([partMessageId, partSequenceOrder], ifNotExists: true))
        
        // Tool Calls indexes
        try db.run(toolCalls.createIndex(toolCallMessageId, ifNotExists: true))
        try db.run(toolCalls.createIndex(toolCallStatus, ifNotExists: true))
        try db.run(toolCalls.createIndex(toolCallName, ifNotExists: true))
        
        // File Changes indexes
        try db.run(fileChanges.createIndex(fileChangeToolCallId, ifNotExists: true))
        try db.run(fileChanges.createIndex(fileChangePath, ifNotExists: true))
        try db.run(fileChanges.createIndex(fileChangeTimestamp, ifNotExists: true))
        
        // Undo Stack indexes
        try db.run(undoStack.createIndex(undoSessionId, ifNotExists: true))
        try db.run(undoStack.createIndex([undoSessionId, undoCreatedAt], ifNotExists: true))
    }

    /// - Input: the newly opened, not yet published startup connection.
    /// - Output: an optional user-only history read index, or the unchanged baseline access path.
    /// - What: preserve created_at and implicit rowid order, without indexing
    ///   assistant rows or rewriting stored messages. A failed optimization
    ///   must not revoke the database's existing prepared-read capability.
    ///   Only startup owns this connection exclusively; the optional DDL
    ///   cannot inherit the required setup's long retry on a busy file.
    /// - Dependencies: SQLite's partial index and existing diagnostic.
    func createOptionalPassiveUserAnchorIndex(on db: Connection) {
        let configuredTimeout = db.busyTimeout
        db.busyTimeout = min(configuredTimeout, 0.05)
        defer { db.busyTimeout = configuredTimeout }
        do {
            try db.execute("""
                CREATE INDEX IF NOT EXISTS messages_passive_user_anchor_order
                ON messages(session_id, created_at) WHERE role = 'user' COLLATE BINARY
                """)
        } catch {
            AppLog.reportFailure("Create optional passive user anchor index", error: error)
        }
    }
    
    // MARK: - FTS5 Full-Text Search
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: создаёт FTS5-таблицу по сообщениям.
    /// - Dependencies: `db` (SQLite FTS5).
    func createFTS5Index(on db: Connection) throws {
        
        // Standalone FTS5 table (no external content mapping to avoid column mismatch issues)
        try db.execute("""
            CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
                content,
                session_title,
                file_paths,
                tool_names
            );
        """)
        
        // Triggers for auto-sync FTS5 index with messages table
        try db.execute("""
            CREATE TRIGGER IF NOT EXISTS messages_ai AFTER INSERT ON messages BEGIN
                INSERT INTO messages_fts(rowid, content, session_title, file_paths, tool_names)
                VALUES (new.rowid, new.content, '', '', '');
            END;
        """)
        
        try db.execute("""
            CREATE TRIGGER IF NOT EXISTS messages_ad AFTER DELETE ON messages BEGIN
                DELETE FROM messages_fts WHERE rowid = old.rowid;
            END;
        """)
        
        try MessageSearchUpdateTrigger.install(
            on: db, name: "messages_au", messagesTable: "messages", searchTable: "messages_fts"
        )
    }
}

/// Installs the same FTS update rule for the global and project message stores.
enum MessageSearchUpdateTrigger {
    /// - Input: a prepared connection and the existing schema object names.
    /// - Output: one up-to-date update trigger; leaves indexed rows untouched.
    /// - What: replaces the old unconditional trigger atomically. Schema
    ///   initialization runs on existing as well as fresh databases. Ordinary
    ///   usage writes and same-text saves don't rewrite the FTS index.
    /// - Dependencies: SQLite transaction and sqlite_master.
    static func install(on db: Connection, name: String, messagesTable: String, searchTable: String,
                        callerOwnsTransaction: Bool = false) throws {
        let trigger = quoted(name)
        let messages = quoted(messagesTable)
        let search = quoted(searchTable)
        let body = """
            \(trigger) AFTER UPDATE ON \(messages)
            WHEN new.content IS NOT old.content OR new.rowid IS NOT old.rowid
            BEGIN
                DELETE FROM \(search) WHERE rowid = old.rowid;
                INSERT INTO \(search)(rowid, content, session_title, file_paths, tool_names)
                VALUES (new.rowid, new.content, '', '', '');
            END
            """
        let definition = "CREATE TRIGGER " + body
        let inspect = "SELECT sql FROM main.sqlite_master WHERE type = 'trigger' AND name = ?"
        guard let current = try db.scalar(inspect, name) as? String else {
            // A fresh or restored namespace needs only one atomic DDL
            // statement. In particular, restore already owns a transaction.
            try db.execute("CREATE TRIGGER IF NOT EXISTS " + body)
            return
        }
        guard current != definition else { return }
        /// - Input: this obsolete trigger while SQLite's writer lock is held.
        /// - Output: its modern replacement, or no change if another opener already installed it.
        /// - What: the project preflight already owns an immediate transaction; never begin a nested transaction.
        /// - Dependencies: exact trigger definition and existing SQLite writer lock.
        func replace() throws {
            guard (try db.scalar(inspect, name) as? String) != definition else { return }
            try db.execute("DROP TRIGGER IF EXISTS main.\(trigger)")
            try db.execute(definition)
        }
        if callerOwnsTransaction { try replace() }
        else { try db.transaction(.immediate, block: replace) }
    }

    /// - Input: a SQLite schema identifier.
    /// - Output: an SQL identifier, delimited and escaped.
    /// - What: quotes schema names, not SQL values.
    /// - Dependencies: String.
    private static func quoted(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
