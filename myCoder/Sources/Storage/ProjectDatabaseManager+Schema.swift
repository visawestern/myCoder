import Foundation
import SQLite
import MyCoderCore

extension ProjectDatabaseManager {
    // MARK: - Schema

    /// - Input: нет.
    /// - Output: нет.
    /// - What: создаёт таблицы ProjectDatabaseManager, если их нет.
    /// - Dependencies: `db`, определения таблиц.
    package func createSchema(callerOwnsTransaction: Bool = false) throws {
        try db.run(sessions.create(ifNotExists: true) { t in
            t.column(sessionId, primaryKey: true)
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
        })
        // Existing per-project databases predate session-goal persistence.
        // CREATE TABLE IF NOT EXISTS does not upgrade them, so add the column
        // explicitly while preserving all existing session rows.
        try addColumnIfMissing(table: tableName(base: "sessions"), column: "session_goal", definition: "TEXT")
        try addColumnIfMissing(table: tableName(base: "sessions"), column: "subagent_status", definition: "TEXT")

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
        // Existing project databases predate usage columns. `CREATE TABLE IF
        // NOT EXISTS` does not upgrade those tables, so make the column
        // contract explicit for databases opened after a schema change.
        try addColumnIfMissing(table: tableName(base: "messages"), column: "cost_usd", definition: "REAL")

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

        try db.run(requestHistory.create(ifNotExists: true) { t in
            t.column(requestHistoryId, primaryKey: true)
            t.column(requestHistorySessionId)
            t.column(requestHistoryType)
            t.column(requestHistoryPayload)
            t.column(requestHistoryCreatedAt)
        })

        try db.run(projectMetadata.create(ifNotExists: true) { t in
            t.column(projectMetadataKey, primaryKey: true)
            t.column(projectMetadataValue)
        })

        try createSpecSchema()

        try db.run(sessions.createIndex(sessionUpdatedAt, ifNotExists: true))
        try db.run(sessions.createIndex(sessionIsArchived, ifNotExists: true))
        try db.run(messages.createIndex(messageSessionId, ifNotExists: true))
        try db.run(messages.createIndex([messageSessionId, messageCreatedAt], ifNotExists: true))
        try db.run(messageParts.createIndex([partMessageId, partSequenceOrder], ifNotExists: true))
        try db.run(toolCalls.createIndex(toolCallMessageId, ifNotExists: true))
        try db.run(fileChanges.createIndex(fileChangeToolCallId, ifNotExists: true))
        try db.run(undoStack.createIndex([undoSessionId, undoCreatedAt], ifNotExists: true))
        try db.run(requestHistory.createIndex([requestHistorySessionId, requestHistoryCreatedAt], ifNotExists: true))

        // First-turn context reads must not invalidate the schema cookie
        // captured by ordinary history admission on the shared database.
        try ProjectMemoryStore.createSchema(db, prefix: tablePrefix)
        try TaskLedgerStore.createSchema(db, prefix: tablePrefix)
        // Snapshot capture happens between planning and model dispatch.
        // Prepare all auxiliary tables before the turn pins schema_version.
        try ProjectSideTableSchema.createAll(db: db, tablePrefix: tablePrefix)
        try createFTS5Index(callerOwnsTransaction: callerOwnsTransaction)
    }

    /// Specification wizard storage. Every table lives in the project's
    /// namespace inside the single global database (`tableName(base:)`) and is
    /// additionally scoped by `project_id`: the wizard keeps immutable TZ
    /// revisions and node history forever, and an explicit scope keeps future
    /// exports/merges unambiguous.
    ///
    /// No foreign keys here on purpose. Revisions, history and node sessions
    /// are an append-only audit trail; cascading deletes would silently erase
    /// exactly the data the wizard promises to preserve.
    /// - Input: нет
    /// - Output: нет
    /// - What: Specification wizard storage. Every table lives in the project's namespace inside the single global database (`tableName(base:)`) and is additionally scoped by `project_id`: the wizard keeps immutable TZ revisions and node history forever, and an explicit scope keeps future exports/merges unambiguous.
    /// - Dependencies: `Table`, `Expression`, `CREATE`, `INDEX`, `IF`, `NOT`
    package func createSpecSchema() throws {
        let settings = Table(tableName(base: "project_spec_settings"))
        try db.run(settings.create(ifNotExists: true) { t in
            t.column(Expression<String>("project_id"), primaryKey: true)
            t.column(Expression<String?>("planner_provider_id"))
            t.column(Expression<String?>("planner_model_id"))
            t.column(Expression<String?>("coder_provider_id"))
            t.column(Expression<String?>("coder_model_id"))
            t.column(Expression<String>("status"), defaultValue: "draft")
            t.column(Expression<String>("current_step"), defaultValue: "setup")
            t.column(Expression<String?>("brief_goal"))
            t.column(Expression<String?>("brief_stack"))
            t.column(Expression<String?>("brief_constraints"))
            t.column(Expression<Int64>("created_at"))
            t.column(Expression<Int64>("updated_at"))
            t.column(Expression<Int64?>("completed_at"))
        })

        let checklist = Table(tableName(base: "spec_checklist_items"))
        try db.run(checklist.create(ifNotExists: true) { t in
            t.column(Expression<String>("id"), primaryKey: true)
            t.column(Expression<String>("project_id"))
            t.column(Expression<String>("item_key"))
            t.column(Expression<String>("title"))
            t.column(Expression<String>("state"))
            t.column(Expression<String?>("detail"))
            t.column(Expression<Int64>("sort_order"))
            t.column(Expression<Int64>("updated_at"))
            t.unique(Expression<String>("project_id"), Expression<String>("item_key"))
        })

        let turns = Table(tableName(base: "spec_wizard_turns"))
        try db.run(turns.create(ifNotExists: true) { t in
            t.column(Expression<String>("id"), primaryKey: true)
            t.column(Expression<String>("project_id"))
            t.column(Expression<String>("role"))
            t.column(Expression<String>("content"))
            t.column(Expression<String?>("suggested_answers"))
            t.column(Expression<Int64>("sequence"))
            t.column(Expression<Int64>("created_at"))
        })

        let revisions = Table(tableName(base: "spec_tz_revisions"))
        try db.run(revisions.create(ifNotExists: true) { t in
            t.column(Expression<String>("id"), primaryKey: true)
            t.column(Expression<String>("project_id"))
            t.column(Expression<Int64>("version"))
            t.column(Expression<String>("content_markdown"))
            t.column(Expression<String?>("summary"))
            t.column(Expression<String>("source"))
            t.column(Expression<String?>("parent_revision_id"))
            t.column(Expression<Int64>("created_at"))
            t.unique(Expression<String>("project_id"), Expression<Int64>("version"))
        })

        let requirements = Table(tableName(base: "spec_requirements"))
        try db.run(requirements.create(ifNotExists: true) { t in
            t.column(Expression<String>("id"), primaryKey: true)
            t.column(Expression<String>("project_id"))
            t.column(Expression<String>("revision_id"))
            t.column(Expression<String>("external_key"))
            t.column(Expression<String>("title"))
            t.column(Expression<String>("description"))
            t.column(Expression<String>("priority"))
            t.column(Expression<String>("status"))
            t.column(Expression<String?>("acceptance_criteria"))
            t.column(Expression<Int64>("created_at"))
            t.column(Expression<Int64>("updated_at"))
            t.unique(Expression<String>("revision_id"), Expression<String>("external_key"))
        })

        let nodes = Table(tableName(base: "spec_nodes"))
        try db.run(nodes.create(ifNotExists: true) { t in
            t.column(Expression<String>("id"), primaryKey: true)
            t.column(Expression<String>("project_id"))
            t.column(Expression<String>("revision_id"))
            t.column(Expression<String>("external_key"))
            t.column(Expression<String>("title"))
            t.column(Expression<String>("description"))
            t.column(Expression<String>("kind"))
            t.column(Expression<String>("status"))
            t.column(Expression<Int64>("sort_order"))
            t.column(Expression<String?>("acceptance_criteria"))
            t.column(Expression<Int64>("created_at"))
            t.column(Expression<Int64>("updated_at"))
            t.unique(Expression<String>("revision_id"), Expression<String>("external_key"))
        })

        let edges = Table(tableName(base: "spec_edges"))
        try db.run(edges.create(ifNotExists: true) { t in
            t.column(Expression<String>("id"), primaryKey: true)
            t.column(Expression<String>("project_id"))
            t.column(Expression<String>("from_node_id"))
            t.column(Expression<String>("to_node_id"))
            t.column(Expression<String>("kind"))
            t.column(Expression<Int64>("created_at"))
            t.unique(
                Expression<String>("project_id"),
                Expression<String>("from_node_id"),
                Expression<String>("to_node_id"),
                Expression<String>("kind")
            )
        })

        let history = Table(tableName(base: "spec_history"))
        try db.run(history.create(ifNotExists: true) { t in
            t.column(Expression<String>("id"), primaryKey: true)
            t.column(Expression<String>("project_id"))
            t.column(Expression<String>("entity_type"))
            t.column(Expression<String>("entity_id"))
            t.column(Expression<String>("action"))
            t.column(Expression<String?>("payload"))
            t.column(Expression<String>("actor"))
            t.column(Expression<Int64>("created_at"))
        })

        let nodeSessions = Table(tableName(base: "spec_node_sessions"))
        try db.run(nodeSessions.create(ifNotExists: true) { t in
            t.column(Expression<String>("id"), primaryKey: true)
            t.column(Expression<String>("project_id"))
            t.column(Expression<String>("node_id"))
            t.column(Expression<String>("session_id"))
            t.column(Expression<String>("state"))
            t.column(Expression<Int64>("created_at"))
            t.column(Expression<Int64>("updated_at"))
            t.unique(Expression<String>("node_id"), Expression<String>("session_id"))
        })

        for sql in [
            "CREATE INDEX IF NOT EXISTS \(tableName(base: "idx_spec_checklist_project_order")) ON \(tableName(base: "spec_checklist_items"))(project_id, sort_order)",
            "CREATE INDEX IF NOT EXISTS \(tableName(base: "idx_spec_turns_project_sequence")) ON \(tableName(base: "spec_wizard_turns"))(project_id, sequence)",
            "CREATE INDEX IF NOT EXISTS \(tableName(base: "idx_spec_tz_project_version")) ON \(tableName(base: "spec_tz_revisions"))(project_id, version)",
            "CREATE INDEX IF NOT EXISTS \(tableName(base: "idx_spec_requirements_revision")) ON \(tableName(base: "spec_requirements"))(revision_id)",
            "CREATE INDEX IF NOT EXISTS \(tableName(base: "idx_spec_nodes_revision_order")) ON \(tableName(base: "spec_nodes"))(revision_id, sort_order)",
            "CREATE INDEX IF NOT EXISTS \(tableName(base: "idx_spec_edges_project")) ON \(tableName(base: "spec_edges"))(project_id)",
            "CREATE INDEX IF NOT EXISTS \(tableName(base: "idx_spec_history_project_created")) ON \(tableName(base: "spec_history"))(project_id, created_at)",
            "CREATE INDEX IF NOT EXISTS \(tableName(base: "idx_spec_node_sessions_node")) ON \(tableName(base: "spec_node_sessions"))(node_id)"
        ] {
            try db.execute(sql)
        }
    }

    /// Validated SQL identifiers for `addColumnIfMissing`. SQL identifiers can
    /// never be parameterized, so instead of interpolating arbitrary caller
    /// strings (injection surface, audit ARCH-05) we validate against the
    /// actual table/column expressions this manager owns and build the
    /// statement only from the validated literals. Table names arrive
    /// prefixed with the project namespace (`p_<hex>_<base>`); the prefix is
    /// stripped before validating against the known base names.
    private enum SchemaIdentifier {
        package static let tables: Set<String> = [
            "sessions", "messages", "message_parts", "tool_calls",
            "file_changes", "undo_stack", "request_history", "project_metadata"
        ]
        package static let columns: Set<String> = [
            "id", "session_id", "title", "created_at", "updated_at", "directory",
            "branch", "agent_mode", "model_id", "provider_id",
            "parent_session_id", "is_archived", "tokens_used", "cost_usd",
            "active_time_seconds", "metadata", "session_goal", "subagent_status",
            "message_id", "role", "content", "prompt_tokens", "completion_tokens",
            "reasoning", "is_streaming", "is_finished", "parent_message_id",
            "edit_of_message_id", "type", "tool_name", "tool_args", "tool_result",
            "tool_call_id", "sequence_order", "arguments", "status", "started_at",
            "completed_at", "error_message", "execution_time_ms",
            "session_goal",
            "tool_call_id", "file_path", "operation", "content_before_compressed",
            "content_after_compressed", "diff", "timestamp", "action_type",
            "target_path", "snapshot_id", "can_undo", "payload", "key", "value"
        ]

        /// - Input: таблица и колонка.
        /// - Output: true, если оба есть в разрешённой схеме.
        /// - What: проверяет по `tables`/`columns`.
        /// - Dependencies: `tables`, `columns`, `stripPrefix`.
        package static func validate(table: String, column: String) -> Bool {
            tables.contains(stripPrefix(table)) && columns.contains(column)
        }

        /// Снять префикс namespace `p_<hex16>_` с имени таблицы.
        /// - Input: `name` — String
        /// - Output: String
        /// - What: Снять префикс namespace `p_<hex16>_` с имени таблицы.
        /// - Dependencies: нет
        private static func stripPrefix(_ name: String) -> String {
            guard name.hasPrefix("p_") else { return name }
            let parts = name.split(separator: "_")
            guard parts.count >= 3,
                  parts[0] == "p",
                  parts[1].count == 16 else { return name }
            return parts.dropFirst(2).joined(separator: "_")
        }
    }

    /// - Input: таблица, колонка, SQL-определение.
    /// - Output: нет; бросает для неразрешённых идентификаторов.
    /// - What: проверяет схему и добавляет колонку через PRAGMA, если её нет.
    /// - Dependencies: `SchemaIdentifier`, `SQLiteSafeQuery`, `db`.
    package func addColumnIfMissing(table: String, column: String, definition: String) throws {
        guard SchemaIdentifier.validate(table: table, column: column) else {
            throw DatabaseValidationError.unallowedIdentifier("ALTER TABLE \(table) ADD COLUMN \(column) was rejected: identifier is not part of the owned schema")
        }
        let existingColumns = try SQLiteSafeQuery.rows(
            db.prepare("PRAGMA table_info(\(table))")
        ).compactMap { row -> String? in
            row[1] as? String
        }
        guard !existingColumns.contains(column) else { return }
        try db.execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }

    package enum DatabaseValidationError: LocalizedError {
        case unallowedIdentifier(String)

        package var errorDescription: String? {
            switch self {
            case .unallowedIdentifier(let message): return message
            }
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: создаёт FTS5-таблицу messages_fts для таблицы сообщений.
    /// - Dependencies: `tableName`, `db` (FTS5).
    package func createFTS5Index(callerOwnsTransaction: Bool = false) throws {
        let messagesTable = tableName(base: "messages")
        let ftsTable = tableName(base: "messages_fts")
        try db.execute("""
            CREATE VIRTUAL TABLE IF NOT EXISTS \(ftsTable) USING fts5(
                content,
                session_title,
                file_paths,
                tool_names
            );
        """)
        try db.execute("""
            CREATE TRIGGER IF NOT EXISTS \(tableName(base: "messages_ai")) AFTER INSERT ON \(messagesTable) BEGIN
                INSERT INTO \(ftsTable)(rowid, content, session_title, file_paths, tool_names)
                VALUES (new.rowid, new.content, '', '', '');
            END;
        """)
        try db.execute("""
            CREATE TRIGGER IF NOT EXISTS \(tableName(base: "messages_ad")) AFTER DELETE ON \(messagesTable) BEGIN
                DELETE FROM \(ftsTable) WHERE rowid = old.rowid;
            END;
        """)
        try MessageSearchUpdateTrigger.install(
            on: db, name: tableName(base: "messages_au"), messagesTable: messagesTable, searchTable: ftsTable,
            callerOwnsTransaction: callerOwnsTransaction
        )
    }
}
