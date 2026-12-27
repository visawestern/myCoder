import Foundation
import SQLite
import MyCoderCore

/// Passive local history projection. Hidden content is not loaded or
/// measured; tool result metadata retains its existing display semantics.
struct HistoryDisplayMessagePart {
    let id: String
    let messageId: String
    let type: String
    let content: String?
    let toolName: String?
    let toolArgs: String?
    let toolCallId: String?
    let sequenceOrder: Int
    let hasToolResult: Bool
    let toolResultLength: Int
}

extension DatabaseManager {
    // MARK: - Ленивая загрузка результатов тулов

    /// Прочитать части сообщения БЕЗ текстов результатов тулов: вместо
    /// `tool_result` приходят флаг наличия и длина. Используется при
    /// загрузке истории чата — спойлеры открывают результаты лениво,
    /// одним запросом, а не тащат все выды при открытии чата.
    ///
    /// Вход: `messageId` — id сообщения.
    /// Выход: записи частей в порядке `sequence_order` с метаданными
    /// результата вместо текста.
    /// Зависимости: SQLite, `SQLiteSafeQuery`.
    /// - Input: `messageId` — String
    /// - Output: [MessagePartRecordLite]
    /// - What: Прочитать части сообщения БЕЗ текстов результатов тулов: вместо `tool_result` приходят флаг наличия и длина. Используется при загрузке истории чата — спойлеры открывают результаты лениво, одним запросом, а не тащат все выды при открытии чата.
    /// - Dependencies: `MessagePartRecordLite`, `DatabaseError.notInitialized`, `SELECT`, `CASE`, `WHEN`, `IN`
    package func getMessagePartsLite(messageId: String) throws -> [MessagePartRecordLite] {
        guard let db = db else { throw DatabaseError.notInitialized }
        let sql = """
            SELECT id, message_id, type,
                   CASE WHEN type IN ('reasoning', 'compiled_context', 'image') THEN NULL ELSE content END AS content,
                   tool_name,
                   NULL AS tool_args,
                   tool_call_id, sequence_order,
                   (tool_result IS NOT NULL) AS has_tool_result,
                   COALESCE(LENGTH(tool_result), 0) AS tool_result_length,
                   COALESCE(LENGTH(content), 0) AS content_length
            FROM message_parts
            WHERE message_id = ?
            ORDER BY sequence_order ASC
        """
        let rows = try SQLiteSafeQuery.rows(db.prepare(sql, [messageId]))
        return rows.compactMap { row in
            guard let id = row[0] as? String else { return nil }
            return MessagePartRecordLite(
                id: id,
                messageId: (row[1] as? String) ?? "",
                type: (row[2] as? String) ?? "",
                content: row[3] as? String,
                toolName: row[4] as? String,
                toolArgs: row[5] as? String,
                toolCallId: row[6] as? String,
                sequenceOrder: (row[7] as? Int64).map(Int.init) ?? 0,
                hasToolResult: (row[8] as? Int64) == 1,
                toolResultLength: (row[9] as? Int64).map(Int.init) ?? 0,
                contentLength: (row[10] as? Int64).map(Int.init) ?? 0
            )
        }
    }

    /// Пакетно достать тексты результатов тулов по callID — ОДНИМ
    /// запросом (без N+1). Возвращает только те записи, у которых текст
    /// результата существует (включая пустую строку).
    ///
    /// Вход: `callIDs` — массив ключей (не должен быть пустым для
    /// запроса; пустой список возвращает пустой словарь).
    /// Выход: словарь «callID → текст результата».
    /// Зависимости: SQLite, `SQLiteSafeQuery`.
    /// - Input: `callIDs` — [String]
    /// - Output: [String: String]
    /// - What: Пакетно достать тексты результатов тулов по callID — ОДНИМ запросом (без N+1). Возвращает только те записи, у которых текст результата существует (включая пустую строку).
    /// - Dependencies: `DatabaseError.notInitialized`, `SELECT`, `COALESCE`, `FROM`, `WHERE`, `IN`
    package func getToolResults(callIDs: [String]) throws -> [String: String] {
        guard let db = db else { throw DatabaseError.notInitialized }
        guard !callIDs.isEmpty else { return [:] }
        let unique = Array(Set(callIDs))
        let placeholders = Array(repeating: "?", count: unique.count).joined(separator: ", ")
        // A legacy bare-call-ID lookup has no message owner. It may not
        // choose arbitrarily between reused IDs, even if only one has a result.
        let sql = """
            SELECT COALESCE(NULLIF(tool_call_id, ''), id), tool_result
            FROM message_parts
            WHERE type = 'tool_call' AND (
                tool_call_id IN (\(placeholders))
                OR ((tool_call_id IS NULL OR tool_call_id = '') AND id IN (\(placeholders)))
            )
        """
        var results: [String: String] = [:]
        var seen: Set<String> = []
        let rows = try db.prepare(sql, unique + unique)
        while let row = try rows.failableNext() {
            guard let key = row[0] as? String else { continue }
            if seen.insert(key).inserted {
                results[key] = row[1] as? String
            } else {
                results.removeValue(forKey: key)
            }
        }
        return results
    }

    /// - Input: exact persisted tool part, expected call/name, message and chat.
    /// - Output: only that still-owned result; empty text and missing stay distinct.
    /// - What: a replaced or foreign part does not fall back to a global call ID.
    /// - Dependencies: `SQLiteSafeQuery`, `message_parts`, `messages`.
    package func getOwnedToolResult(partID: String, callID: String, toolName: String,
                                    messageID: String, sessionID: String) throws -> String? {
        guard let db else { throw DatabaseError.notInitialized }
        let sql = """
            SELECT part.tool_result
            FROM message_parts AS part
            JOIN messages AS owner ON owner.id = part.message_id
            WHERE part.id = ? AND part.message_id = ? AND owner.session_id = ?
              AND part.type = 'tool_call' AND COALESCE(part.tool_name, '') = ?
              AND COALESCE(NULLIF(part.tool_call_id, ''), part.id) = ?
            """
        return try SQLiteSafeQuery.rows(db.prepare(sql, [partID, messageID, sessionID, toolName, callID]))
            .first?.first as? String
    }

    /// Lite-части сразу многих сообщений — пакетными запросами вместо
    /// одного запроса на сообщение (owner 2026-12-12: «долгая загрузка
    /// чата и сообщений»; открытие окна из 60 сообщений делало 60 запросов).
    ///
    /// Вход: `messageIds` — id сообщений (пустой массив → пустой словарь).
    /// Выход: «id сообщения → его части в порядке `sequence_order`».
    /// Что: тот же SELECT, что у поштучного чтения, с `IN (…)`.
    /// Зависимости: SQLite, `SQLiteSafeQuery`; пачки по 400 id держат
    /// число параметров ниже лимита SQLite (999).
    package func getMessagePartsLite(messageIds: [String]) throws -> [String: [MessagePartRecordLite]] {
        try readBatchedMessageParts(messageIds: messageIds, includeContentLength: true) { id, messageId, row in
            MessagePartRecordLite(
                id: id,
                messageId: messageId,
                type: (row[2] as? String) ?? "",
                content: row[3] as? String,
                toolName: row[4] as? String,
                toolArgs: row[5] as? String,
                toolCallId: row[6] as? String,
                sequenceOrder: (row[7] as? Int64).map(Int.init) ?? 0,
                hasToolResult: (row[8] as? Int64) == 1,
                toolResultLength: (row[9] as? Int64).map(Int.init) ?? 0,
                contentLength: (row[10] as? Int64).map(Int.init) ?? 0
            )
        }
    }

    /// - Input: ids of visible local history rows.
    /// - Output: only the fields consumed by their existing display conversion.
    /// - What: skips a scan of hidden reasoning, image and context text just to measure its unused length.
    /// - Dependencies: readBatchedMessageParts. No changes to deferred hydration or result metadata.
    func getMessagePartsForHistoryDisplay(messageIds: [String], connection: Connection? = nil,
                                          ownedBySessionID: String? = nil, strictInlineText: Bool = false)
        throws -> [String: [HistoryDisplayMessagePart]] {
        try readBatchedMessageParts(messageIds: messageIds, includeContentLength: false,
            connection: connection, ownedBySessionID: ownedBySessionID, strictInlineText: strictInlineText) { id, messageId, row in
            HistoryDisplayMessagePart(
                id: id,
                messageId: messageId,
                type: (row[2] as? String) ?? "",
                content: row[3] as? String,
                toolName: row[4] as? String,
                toolArgs: row[5] as? String,
                toolCallId: row[6] as? String,
                sequenceOrder: (row[7] as? Int64).map(Int.init) ?? 0,
                hasToolResult: (row[8] as? Int64) == 1,
                toolResultLength: (row[9] as? Int64).map(Int.init) ?? 0
            )
        }
    }

    /// - Input: a bounded list of message ids, optional legacy content-length projection and row mapper.
    /// - Output: parts grouped by their owning message and ordered by sequence.
    /// - What: shares the exact batched local read; display callers need no LENGTH(content).
    /// - Dependencies: SQLiteSafeQuery.
    private func readBatchedMessageParts<Part>(
        messageIds: [String], includeContentLength: Bool,
        connection: Connection? = nil, ownedBySessionID: String? = nil, strictInlineText: Bool = false,
        makePart: (String, String, [Binding?]) -> Part
    ) throws -> [String: [Part]] {
        guard (connection == nil) == (ownedBySessionID == nil), !strictInlineText || ownedBySessionID != nil,
              let db = connection ?? self.db else { throw DatabaseError.notInitialized }
        let unique = Array(Set(messageIds))
        guard !unique.isEmpty else { return [:] }
        let contentLength = includeContentLength ? ", COALESCE(LENGTH(content), 0) AS content_length" : ""
        let displayContent = "CASE WHEN type IN ('reasoning', 'compiled_context', 'image') THEN NULL ELSE content END"
        // Strict ordinary inline reads validate the originally visible text
        // as bytes in this one query. Reasoning, images and context stay omitted.
        let selectedText = strictInlineText ? """
            CASE WHEN type = 'text' COLLATE BINARY
                 THEN CASE WHEN typeof(content) IN ('text', 'null') THEN CAST(content AS BLOB) ELSE X'ff' END
                 ELSE \(displayContent) END
            """ : displayContent
        var grouped: [String: [Part]] = [:]
        var start = 0
        while start < unique.count {
            let chunk = Array(unique[start..<min(start + 400, unique.count)])
            start += chunk.count
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let ownerFilter = ownedBySessionID == nil ? "" :
                " AND EXISTS (SELECT 1 FROM messages AS owner WHERE owner.id = message_parts.message_id COLLATE BINARY AND typeof(owner.session_id) = 'text' AND CAST(owner.session_id AS BLOB) = ?)"
            let sql = """
                SELECT id, message_id, type,
                       \(selectedText) AS content,
                       tool_name,
                       NULL AS tool_args,
                       tool_call_id, sequence_order,
                       (tool_result IS NOT NULL) AS has_tool_result,
                       COALESCE(LENGTH(tool_result), 0) AS tool_result_length\(contentLength)
                FROM message_parts
                WHERE message_id IN (\(placeholders))\(ownerFilter)
                ORDER BY message_id, sequence_order ASC
            """
            var bindings: [Binding?] = chunk.map { $0 }
            if let ownedBySessionID { bindings.append(Blob(bytes: Array(ownedBySessionID.utf8))) }
            for stored in try SQLiteSafeQuery.rows(db.prepare(sql, bindings)) {
                var row = stored
                if strictInlineText, row.count == 10, (row[2] as? String) == "text", let value = row[3] {
                    guard let text = PassiveVisualHistorySQL.strictText(value) else {
                        throw StrictPassiveOrdinaryPartsError.malformed
                    }
                    row[3] = text
                }
                if ownedBySessionID != nil, !Self.validStrictHistoryDisplayPart(row, messageIDs: chunk) {
                    throw StrictPassiveOrdinaryPartsError.malformed
                }
                guard let id = row[0] as? String, let messageId = row[1] as? String else { continue }
                grouped[messageId, default: []].append(makePart(id, messageId, row))
            }
        }
        return grouped
    }

    /// - Input: one actual owner-bound lite display part row.
    /// - Output: valid typed fields for the existing display mapper, or denial.
    /// - What: malformed required/optional fields cannot become synthetic empty
    ///   parts on a strict ordinary page; legacy nil-owner reads are unchanged.
    /// - Dependencies: exact message IDs and SQLite binding types.
    private static func validStrictHistoryDisplayPart(_ row: [Binding?], messageIDs: [String]) -> Bool {
        guard row.count == 10, let id = row[0] as? String, !id.isEmpty,
              let messageID = row[1] as? String,
              messageIDs.contains(where: { $0.utf8.elementsEqual(messageID.utf8) }),
              row[2] is String, row[7] is Int64, let hasResult = row[8] as? Int64,
              hasResult == 0 || hasResult == 1, let resultLength = row[9] as? Int64,
              resultLength >= 0 else { return false }
        return row[3...6].allSatisfy { $0 == nil || $0 is String }
    }

    private enum StrictPassiveOrdinaryPartsError: Error {
        case malformed
    }
}
