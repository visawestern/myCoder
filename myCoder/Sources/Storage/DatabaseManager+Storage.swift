import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    // MARK: - Raw SQL Execution (for undo stack и других операций)
    
    /// Выполнить raw SQL запрос (INSERT/UPDATE/DELETE)
    package func exec(_ sql: String) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.execute(sql)
    }
    
    /// Выполнить raw SQL запрос и вернуть результаты
    package func query(_ sql: String) throws -> [[Any]] {
        guard let db = db else { throw DatabaseError.notInitialized }
        var results: [[Any]] = []
        for row in try SQLiteSafeQuery.rows(db.prepare(sql)) {
            results.append(row as [Any])
        }
        return results
    }
    
    package func getLastVacuumDate() -> Date? {
        UserDefaults.standard.object(forKey: "lastDatabaseVacuum") as? Date
    }
    
    package func setLastVacuumDate(_ date: Date) {
        UserDefaults.standard.set(date, forKey: "lastDatabaseVacuum")
    }
    
    package func performMaintenanceIfNeeded() {
        queue.async {
            // Vacuum
            if let lastVacuum = self.getLastVacuumDate() {
                let daysSinceVacuum = Date().timeIntervalSince(lastVacuum) / 86400
                if daysSinceVacuum > 7 {
                    AppLog.attempt("Weekly database vacuum") { try self.vacuum() }
                    self.setLastVacuumDate(Date())
                }
            } else {
                AppLog.attempt("First database vacuum") { try self.vacuum() }
                self.setLastVacuumDate(Date())
            }
            
            // Auto-archive sessions older than 7 days
            AppLog.attempt("Auto-archive chats older than 7 days") {
                try self.archiveSessionsOlderThan(days: 7)
            }
        }
    }
    
    // MARK: - Storage Management
    
    /// Archive sessions not updated in more than `days` days
    package func archiveSessionsOlderThan(days: Int) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        let cutoff = Int64(Date().timeIntervalSince1970) - Int64(max(0, days) * 86400)
        let oldSessions = sessions.filter(sessionUpdatedAt < cutoff && sessionIsArchived == false)
        try db.run(oldSessions.update(sessionIsArchived <- true))
    }
    
    /// Unarchive a session
    package func unarchiveSession(id: String) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        // Only an actually archived session changes state. Touching
        // `updated_at` for an already active session made every chat click
        // reorder the sidebar (the chat jumped to the top of the list).
        //
        // The condition lives in the UPDATE itself: a separate read would
        // crash on a missing row or a NULL `is_archived` (SQLite.swift force
        // unwraps the scalar binding) and would race with a concurrent write.
        try db.run(
            "UPDATE sessions SET is_archived = 0, updated_at = ? WHERE id = ? AND is_archived IS NOT 0",
            Int64(Date().timeIntervalSince1970),
            id
        )
    }
    
    /// Hard delete all archived sessions and their dependents. Foreign keys
    /// are OFF by SQLite default, so declared schema cascades never fire
    /// (F-R5-1): every session goes through `deleteSession(id:)`, which
    /// removes messages, parts, tool calls, file changes, undo rows,
    /// expected tasks and routes explicitly.
    package func deleteArchivedSessions() throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        let archivedIDs = try SQLiteSafeQuery.rows(
            db.prepareRowIterator(sessions.filter(sessionIsArchived == true).select(sessionId))
        ).map { $0[sessionId] }
        var count = 0
        for id in archivedIDs where try deleteSession(id: id) { count += 1 }
        return count
    }

    /// Hard delete one session and its messages. Foreign keys are OFF by
    /// SQLite default, so dependents are removed explicitly (schema FKs alone
    /// leave orphaned messages/parts behind).
    @discardableResult
    package func deleteSession(id: String) throws -> Bool {
        guard let db = db else { throw DatabaseError.notInitialized }
        // Один атомарный шаг: сбой посреди удаления больше не оставляет
        // сирот (аудит 2026-12-11, F19).
        var deleted = false
        try db.transaction {
            deleted = try deleteSessionRows(id: id, db: db)
        }
        return deleted
    }

    /// - Input: блок записей.
    /// - Output: none; ошибка блока откатывает все его записи.
    /// - What: выполняет блок в одной транзакции SQLite.
    /// - Dependencies: `db` (SQLite.swift `Connection.transaction`).
    package func inTransaction(_ body: () throws -> Void) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.transaction { try body() }
    }

    /// - Input: id чата и открытое соединение.
    /// - Output: true, если строка чата была удалена.
    /// - What: удаляет чат со всеми зависимыми строками; вызывается внутри
    ///   транзакции `deleteSession`.
    /// - Dependencies: таблицы сообщений, частей, вызовов, изменений файлов,
    ///   undo, ожидаемых задач и маршрутов.
    private func deleteSessionRows(id: String, db: Connection) throws -> Bool {
        let messageIDs = try SQLiteSafeQuery.rows(
            db.prepareRowIterator(messages.filter(messageSessionId == id).select(messageId))
        ).map { $0[messageId] }
        if !messageIDs.isEmpty {
            let callIDs = try SQLiteSafeQuery.rows(
                db.prepareRowIterator(toolCalls.filter(messageIDs.contains(toolCallMessageId)).select(toolCallId))
            ).map { $0[toolCallId] }
            if !callIDs.isEmpty {
                try db.run(fileChanges.filter(callIDs.contains(fileChangeToolCallId)).delete())
            }
            try db.run(toolCalls.filter(messageIDs.contains(toolCallMessageId)).delete())
            try db.run(messageParts.filter(messageIDs.contains(partMessageId)).delete())
            try db.run(messages.filter(messageIDs.contains(messageId)).delete())
        }
        try db.run(undoStack.filter(undoSessionId == id).delete())
        // Expected tasks are children of the chat too; FKs are off by
        // default, so remove them explicitly or they outlive the chat and
        // could block commits forever.
        try db.run(expectedTasks.filter(expectedTaskSessionId == id).delete())
        try db.run(sessionRoutes.filter(sessionRouteSessionId == id).delete())
        return try db.run(sessions.filter(sessionId == id).delete()) > 0
    }
    
    /// Hard delete sessions older than N days, with all dependents (see
    /// `deleteArchivedSessions` — FK cascades are inert with foreign_keys OFF).
    package func deleteSessionsOlderThan(days: Int) throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        let cutoff = Int64(Date().timeIntervalSince1970) - Int64(max(0, days) * 86400)
        let oldIDs = try SQLiteSafeQuery.rows(
            db.prepareRowIterator(sessions.filter(sessionUpdatedAt < cutoff).select(sessionId))
        ).map { $0[sessionId] }
        var count = 0
        for id in oldIDs where try deleteSession(id: id) { count += 1 }
        return count
    }
    
    /// Count messages in the database
    package func messageCount() throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try db.scalar(messages.count)
    }

    /// Count messages of one session. Used for tail-paging the history
    /// (newest-N initial load + older pages) without fetching everything.
    package func countMessages(sessionId sessionIdValue: String) throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try db.scalar(messages.filter(messageSessionId == sessionIdValue).count)
    }

    /// User messages that carry visible text — the unit the chat navigator
    /// numbers across the whole session.
    package func countUserMessages(sessionId sessionIdValue: String) throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        let query = messages.filter(
            messageSessionId == sessionIdValue &&
            messageRole == "user" &&
            messageContent != ""
        )
        return try db.scalar(query.count)
    }

    /// Read real per-message usage data points for statistics (plan Раздел 10
    /// Блок 2 п.13-14). Uses the existing model_id/provider_id/prompt_tokens/
    /// completion_tokens/cost_usd columns. costUSD is nil only when the
    /// provider reported no cost (local).
    package func usageDataPoints() throws -> [UsageDataPoint] {
        guard let db = db else { throw DatabaseError.notInitialized }
        var points: [UsageDataPoint] = []
        let query = messages.filter(messageRole == "assistant")
        for row in try SQLiteSafeQuery.rows(db.prepareRowIterator(query)) {
            let prompt = Int(row[messagePromptTokens] ?? 0)
            let completion = Int(row[messageCompletionTokens] ?? 0)
            guard prompt > 0 || completion > 0 else { continue }
            let model = row[messageModelId] ?? "unknown"
            let provider = row[messageProviderId] ?? "unknown"
            let ts = Date(timeIntervalSince1970: TimeInterval(row[messageCreatedAt]))
            points.append(UsageDataPoint(
                timestamp: ts, model: model, provider: provider,
                promptTokens: prompt, completionTokens: completion, costUSD: row[messageCostUsd]
            ))
        }
        return points
    }
    
    /// Count sessions per project
    package func sessionCountsByProject() throws -> [(projectId: String, active: Int, archived: Int)] {
        guard let db = db else { throw DatabaseError.notInitialized }
        var results: [(String, Int, Int)] = []
        // Active
        for row in try SQLiteSafeQuery.rows(db.prepare("SELECT project_id, COUNT(*) FROM sessions WHERE is_archived = 0 GROUP BY project_id")) {
            if let pid = row[0] as? String, let count = row[1] as? Int64 {
                results.append((pid, Int(count), 0))
            }
        }
        // Archived
        for row in try SQLiteSafeQuery.rows(db.prepare("SELECT project_id, COUNT(*) FROM sessions WHERE is_archived = 1 GROUP BY project_id")) {
            if let pid = row[0] as? String, let count = row[1] as? Int64 {
                if let idx = results.firstIndex(where: { $0.0 == pid }) {
                    results[idx] = (pid, results[idx].1, Int(count))
                } else {
                    results.append((pid, 0, Int(count)))
                }
            }
        }
        return results
    }
    
    /// Total database file size in bytes
    package func databaseFileSize() -> UInt64 {
        guard !isInMemory else { return 0 }
        let path = dbPath
        guard let attrs = AppLog.attempt("Read database file size", {
            try FileManager.default.attributesOfItem(atPath: path)
        }) else { return 0 }
        return (attrs[.size] as? UInt64) ?? 0
    }
}
