import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    // MARK: - Raw SQL Execution (for undo stack и других операций)
    
    /// Выполнить raw SQL запрос (INSERT/UPDATE/DELETE)
    /// - Input: `sql` — String
    /// - Output: нет
    /// - What: Выполнить raw SQL запрос (INSERT/UPDATE/DELETE)
    /// - Dependencies: `DatabaseError.notInitialized`
    package func exec(_ sql: String) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.execute(sql)
    }
    
    /// Выполнить raw SQL запрос и вернуть результаты
    /// - Input: `sql` — String
    /// - Output: [[Any]]
    /// - What: Выполнить raw SQL запрос и вернуть результаты
    /// - Dependencies: `DatabaseError.notInitialized`, `SQLiteSafeQuery.rows`
    package func query(_ sql: String) throws -> [[Any]] {
        guard let db = db else { throw DatabaseError.notInitialized }
        var results: [[Any]] = []
        for row in try SQLiteSafeQuery.rows(db.prepare(sql)) {
            results.append(row as [Any])
        }
        return results
    }
    
    /// - Input: нет.
    /// - Output: дата последнего vacuum или nil.
    /// - What: читает значение из UserDefaults.
    /// - Dependencies: `UserDefaults.standard`.
    package func getLastVacuumDate() -> Date? {
        UserDefaults.standard.object(forKey: "lastDatabaseVacuum") as? Date
    }
    
    /// - Input: `date`.
    /// - Output: нет.
    /// - What: сохраняет дату vacuum в UserDefaults.
    /// - Dependencies: `UserDefaults.standard`.
    package func setLastVacuumDate(_ date: Date) {
        UserDefaults.standard.set(date, forKey: "lastDatabaseVacuum")
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: в фоне делает vacuum и обслуживание БД, если прошло больше недели.
    /// - Dependencies: `queue`, `getLastVacuumDate`.
    package func performMaintenanceIfNeeded() {
        queue.async {
            self.runMaintenance(lastVacuumDate: self.getLastVacuumDate(), now: Date()) {
                self.setLastVacuumDate($0)
            }
        }
    }

    /// - Input: caller-owned defaults suite and explicit current time.
    /// - Output: whether the suite could be opened and the scheduled pass finished.
    /// - What: runs the same database maintenance without reading or writing standard defaults.
    /// - Dependencies: queue, UserDefaults persistentDomain, runMaintenance.
    package func performMaintenanceIfNeeded(defaultsSuiteName: String, now: Date) async -> Bool {
        guard !defaultsSuiteName.isEmpty, defaultsSuiteName != UserDefaults.globalDomain else { return false }
        return await withCheckedContinuation { continuation in
            queue.async {
                guard let defaults = UserDefaults(suiteName: defaultsSuiteName) else {
                    continuation.resume(returning: false)
                    return
                }
                let last = defaults.persistentDomain(forName: defaultsSuiteName)?["lastDatabaseVacuum"] as? Date
                self.runMaintenance(lastVacuumDate: last, now: now) {
                    defaults.set($0, forKey: "lastDatabaseVacuum")
                }
                continuation.resume(returning: true)
            }
        }
    }

    /// - Input: previous maintenance date, current time, and an exact date writer.
    /// - Output: none.
    /// - What: performs the original vacuum cadence and archive cutoff in one owned pass.
    /// - Dependencies: AppLog, vacuum, archiveSessionsOlderThan.
    private func runMaintenance(lastVacuumDate: Date?, now: Date, recordVacuumDate: (Date) -> Void) {
        if let lastVacuum = lastVacuumDate {
            let daysSinceVacuum = now.timeIntervalSince(lastVacuum) / 86400
            if daysSinceVacuum > 7 {
                AppLog.attempt("Weekly database vacuum") { try self.vacuum() }
                recordVacuumDate(now)
            }
        } else {
            AppLog.attempt("First database vacuum") { try self.vacuum() }
            recordVacuumDate(now)
        }

        AppLog.attempt("Auto-archive chats older than 7 days") {
            try self.archiveSessionsOlderThan(days: 7, now: now)
        }
    }
    
    // MARK: - Storage Management
    
    /// Archive sessions not updated in more than `days` days
    /// - Input: number of days and the current time.
    /// - Output: none.
    /// - What: Archive sessions not updated in more than `days` days.
    /// - Dependencies: `DatabaseError.notInitialized`.
    package func archiveSessionsOlderThan(days: Int, now: Date = Date()) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        let cutoff = Int64(now.timeIntervalSince1970) - Int64(max(0, days) * 86400)
        let oldSessions = sessions.filter(sessionUpdatedAt < cutoff && sessionIsArchived == false)
        try db.run(oldSessions.update(sessionIsArchived <- true))
    }
    
    /// Unarchive a session
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Unarchive a session
    /// - Dependencies: `DatabaseError.notInitialized`, `UPDATE`, `SET`, `WHERE`, `AND`, `IS`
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
    
    /// - Input: нет.
    /// - Output: число чатов, удалённых после успешной транзакции.
    /// - What: удаляет всё ещё архивные чаты и их зависимые записи; при сбое откатывает пакет.
    /// - Dependencies: DatabaseError.notInitialized, SessionBulkDeletion.
    package func deleteArchivedSessions() throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try SessionBulkDeletion.run(on: db, eligible: sessions.filter(sessionIsArchived == true),
                                           idColumn: sessionId) { id, row in
            try deleteSessionRows(id: id, db: db, guardedSession: row)
        }
    }

    /// Hard delete one session and its messages. Foreign keys are OFF by
    /// SQLite default, so dependents are removed explicitly (schema FKs alone
    /// leave orphaned messages/parts behind).
    @discardableResult
    /// - Input: `id` — String
    /// - Output: Bool
    /// - What: Hard delete one session and its messages. Foreign keys are OFF by SQLite default, so dependents are removed explicitly (schema FKs alone leave orphaned messages/parts behind).
    /// - Dependencies: `DatabaseError.notInitialized`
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

    /// - Input: id чата, открытое соединение и тот же предикат для пакетного удаления.
    /// - Output: true, если строка чата была удалена.
    /// - What: удаляет зависимые строки и чат; вызывается только внутри транзакции.
    /// - Dependencies: таблицы сообщений, частей, вызовов, изменений файлов,
    ///   undo, ожидаемых задач и маршрутов.
    private func deleteSessionRows(id: String, db: Connection, guardedSession: Table? = nil) throws -> Bool {
        let messageIDs = try SQLiteSafeQuery.rows(
            db.prepareRowIterator(messages.filter(messageSessionId == id).select(messageId))
        ).map { $0[messageId] }
        if !messageIDs.isEmpty {
            // Same explicit chat deletion transaction; no authority extends
            // to other sessions or to later generic snapshot updates.
            try db.run("""
                DELETE FROM ordinary_wire_ledger WHERE session_id=? COLLATE BINARY
                  AND assistant_rowid IN (SELECT rowid FROM messages WHERE session_id=? COLLATE BINARY)
                """, id, id)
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
        let row = guardedSession ?? sessions.filter(sessionId == id)
        return try db.run(row.delete()) > 0
    }
    
    /// - Input: срок хранения в днях.
    /// - Output: число чатов, удалённых после успешной транзакции.
    /// - What: удаляет только чаты старше рассчитанной даты, не меняя исходное условие.
    /// - Dependencies: DatabaseError.notInitialized, SessionBulkDeletion.
    package func deleteSessionsOlderThan(days: Int) throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        let cutoff = Int64(Date().timeIntervalSince1970) - Int64(max(0, days) * 86400)
        return try SessionBulkDeletion.run(on: db, eligible: sessions.filter(sessionUpdatedAt < cutoff),
                                           idColumn: sessionId) { id, row in
            try deleteSessionRows(id: id, db: db, guardedSession: row)
        }
    }
    
    /// Count messages in the database
    /// - Input: нет
    /// - Output: Int
    /// - What: Count messages in the database
    /// - Dependencies: `DatabaseError.notInitialized`
    package func messageCount() throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try db.scalar(messages.count)
    }

    /// Count messages of one session. Used for tail-paging the history
    /// (newest-N initial load + older pages) without fetching everything.
    /// - Input: `sessionIdValue` — String
    /// - Output: Int
    /// - What: Count messages of one session. Used for tail-paging the history (newest-N initial load + older pages) without fetching everything.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func countMessages(sessionId sessionIdValue: String) throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try db.scalar(messages.filter(messageSessionId == sessionIdValue).count)
    }

    /// User messages that carry visible text — the unit the chat navigator
    /// numbers across the whole session.
    /// - Input: `sessionIdValue` — String
    /// - Output: Int
    /// - What: User messages that carry visible text — the unit the chat navigator numbers across the whole session.
    /// - Dependencies: `DatabaseError.notInitialized`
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
    /// - Input: нет
    /// - Output: [UsageDataPoint]
    /// - What: Read real per-message usage data points for statistics (plan Раздел 10 Блок 2 п.13-14). Uses the existing model_id/provider_id/prompt_tokens/ completion_tokens/cost_usd columns. costUSD is nil only when the provider reported no cost (local).
    /// - Dependencies: `UsageDataPoint`, `DatabaseError.notInitialized`, `SQLiteSafeQuery.rows`, `TimeInterval`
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
    /// - Input: нет
    /// - Output: [(projectId: String, active: Int, archived: Int)]
    /// - What: Count sessions per project
    /// - Dependencies: `DatabaseError.notInitialized`, `SQLiteSafeQuery.rows`, `SELECT`, `COUNT`, `FROM`, `WHERE`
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
    /// - Input: нет
    /// - Output: UInt64
    /// - What: Total database file size in bytes
    /// - Dependencies: `UInt64`, `FileManager.default`
    package func databaseFileSize() -> UInt64 {
        guard !isInMemory else { return 0 }
        let path = dbPath
        guard let attrs = AppLog.attempt("Read database file size", {
            try FileManager.default.attributesOfItem(atPath: path)
        }) else { return 0 }
        return (attrs[.size] as? UInt64) ?? 0
    }
}
