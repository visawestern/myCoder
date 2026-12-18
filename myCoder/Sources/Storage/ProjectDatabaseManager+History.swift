import Foundation
import SQLite
import MyCoderCore

extension ProjectDatabaseManager {
    // MARK: - Request History (non-chat operations: file edits, commands, applied tool calls)

    /// - Input: id сессии, тип, payload.
    /// - Output: нет.
    /// - What: вставляет запись истории запросов.
    /// - Dependencies: `db`, `requestHistory`, `touch`.
    package func recordRequestHistory(sessionId sessionIdValue: String?, type: String, payload: String) throws {
        touch()
        try db.run(requestHistory.insert(
            requestHistoryId <- UUID().uuidString,
            requestHistorySessionId <- sessionIdValue,
            requestHistoryType <- type,
            requestHistoryPayload <- payload,
            requestHistoryCreatedAt <- Int64(Date().timeIntervalSince1970)
        ))
    }

    /// - Input: id сессии (или nil), лимит.
    /// - Output: записи истории.
    /// - What: фильтрует по сессии и ограничивает, читая из БД.
    /// - Dependencies: `db`, `requestHistory`, `touch`.
    package func getRequestHistory(sessionId sessionIdValue: String? = nil, limit: Int? = 200) throws -> [ProjectRequestHistoryRecord] {
        touch()
        var base = requestHistory
        if let sessionIdValue {
            base = base.filter(requestHistorySessionId == sessionIdValue)
        }
        var query = base.order(requestHistoryCreatedAt.asc)
        if let limit {
            query = base.order(requestHistoryCreatedAt.asc).limit(limit)
        }
        return try SQLiteSafeQuery.rows(db.prepareRowIterator(query)).map { row in
            ProjectRequestHistoryRecord(
                id: row[requestHistoryId],
                sessionId: row[requestHistorySessionId],
                type: row[requestHistoryType],
                payload: row[requestHistoryPayload],
                createdAt: Date(timeIntervalSince1970: TimeInterval(row[requestHistoryCreatedAt]))
            )
        }
    }

    // MARK: - Undo Stack (point-in-time, per-entry rollback)

    /// - Input: поля undo-записи.
    /// - Output: нет.
    /// - What: вставляет запись в undo_stack.
    /// - Dependencies: `db`, `undoStack`, `touch`.
    package func insertUndoEntry(
        id: String,
        sessionId sessionIdValue: String,
        actionType: String,
        targetPath: String?,
        snapshotId: String?,
        metadata: String? = nil
    ) throws {
        touch()
        try db.run(undoStack.insert(
            or: .replace,
            undoId <- id,
            undoSessionId <- sessionIdValue,
            undoActionType <- actionType,
            undoTargetPath <- targetPath,
            undoSnapshotId <- snapshotId,
            undoMetadata <- metadata,
            undoCreatedAt <- Int64(Date().timeIntervalSince1970),
            undoCanUndo <- true
        ))
    }

    /// Номер сообщения из метаданных undo-записи. Старые записи метаданных не
    /// имеют — для них возвращается nil, и откат использует время.
    /// - Input: `raw` — String?
    /// - Output: String?
    /// - What: Номер сообщения из метаданных undo-записи. Старые записи метаданных не имеют — для них возвращается nil, и откат использует время.
    /// - Dependencies: `JSONSerialization.jsonObject`
    package static func undoMessageId(fromMetadata raw: String?) -> String? {
        guard let raw,
              let data = raw.data(using: .utf8),
              let object = AppLog.attempt("Parse undo entry metadata", {
                  try JSONSerialization.jsonObject(with: data)
              }) as? [String: Any],
              let id = object["messageId"] as? String,
              !id.isEmpty else { return nil }
        return id
    }

    /// Returns undo entries newest-first, matching how a rollback list is
    /// presented to the user (most recent action on top).
    /// - Input: `sessionIdValue` — String, `onlyUsable` — Bool
    /// - Output: [ProjectUndoEntryRecord]
    /// - What: Returns undo entries newest-first, matching how a rollback list is presented to the user (most recent action on top).
    /// - Dependencies: `ProjectUndoEntryRecord`, `SQLiteSafeQuery.rows`, `TimeInterval`
    package func getUndoStack(sessionId sessionIdValue: String, onlyUsable: Bool = false) throws -> [ProjectUndoEntryRecord] {
        touch()
        var query = undoStack.filter(undoSessionId == sessionIdValue)
        if onlyUsable {
            query = query.filter(undoCanUndo == true)
        }
        return try SQLiteSafeQuery.rows(db.prepareRowIterator(query.order(undoCreatedAt.desc))).map { row in
            ProjectUndoEntryRecord(
                id: row[undoId],
                sessionId: row[undoSessionId],
                actionType: row[undoActionType],
                targetPath: row[undoTargetPath],
                snapshotId: row[undoSnapshotId],
                createdAt: Date(timeIntervalSince1970: TimeInterval(row[undoCreatedAt])),
                canUndo: row[undoCanUndo],
                messageId: Self.undoMessageId(fromMetadata: row[undoMetadata])
            )
        }
    }

    /// Marks a specific undo entry as consumed (soft delete), independent of
    /// every other entry — this is what makes point-in-time (not just
    /// "undo everything") rollback possible.
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Marks a specific undo entry as consumed (soft delete), independent of every other entry — this is what makes point-in-time (not just "undo everything") rollback possible.
    /// - Dependencies: нет
    package func markUndoEntryUsed(id: String) throws {
        touch()
        let row = undoStack.filter(undoId == id)
        try db.run(row.update(undoCanUndo <- false))
    }

    /// - Input: `id`.
    /// - Output: запись или nil.
    /// - What: ищет по id и маппит строку.
    /// - Dependencies: `db`, `undoStack`, `ProjectUndoEntryRecord`.
    package func getUndoEntry(id: String) throws -> ProjectUndoEntryRecord? {
        touch()
        guard let row = try db.pluck(undoStack.filter(undoId == id)) else { return nil }
        return ProjectUndoEntryRecord(
            id: row[undoId],
            sessionId: row[undoSessionId],
            actionType: row[undoActionType],
            targetPath: row[undoTargetPath],
            snapshotId: row[undoSnapshotId],
            createdAt: Date(timeIntervalSince1970: TimeInterval(row[undoCreatedAt])),
            canUndo: row[undoCanUndo],
            messageId: Self.undoMessageId(fromMetadata: row[undoMetadata])
        )
    }

    // MARK: - Full-Text Search

    /// - Input: запрос и лимит.
    /// - Output: id сообщений из FTS.
    /// - What: ищет по FTS-таблице проекта.
    /// - Dependencies: `tableName`, `db`.
    package func searchMessages(query: String, limit: Int = 50) throws -> [String] {
        touch()
        let ftsTable = tableName(base: "messages_fts")
        let messagesTable = tableName(base: "messages")
        let sql = """
            SELECT \(messagesTable).id FROM \(ftsTable)
            JOIN \(messagesTable) ON \(messagesTable).rowid = \(ftsTable).rowid
            WHERE \(ftsTable) MATCH ?
            ORDER BY rank
            LIMIT ?
        """
        var ids: [String] = []
        for row in try SQLiteSafeQuery.rows(db.prepare(sql, [query, limit])) {
            if let id = row[0] as? String {
                ids.append(id)
            }
        }
        return ids
    }
}
