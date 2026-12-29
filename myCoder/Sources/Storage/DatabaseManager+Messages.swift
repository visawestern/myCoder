import Foundation
import SQLite
import MyCoderCore

/// Positions supplied by the same bounded, session-owned SELECT that loaded
/// the canonical opening messages. No history payload, cursor, success claim,
/// or native viewport authority survives in this value.
package struct LocalPassiveOpeningTailWitness: Equatable, Sendable {
    package let sessionID: String
    package let limit: Int
    package let positions: [LocalDisplayHistoryPosition]
    package let databaseGeneration: DatabaseStartupReadReceipt

    fileprivate init(sessionID: String, limit: Int, positions: [LocalDisplayHistoryPosition],
                     databaseGeneration: DatabaseStartupReadReceipt) {
        self.sessionID = sessionID
        self.limit = limit
        self.positions = positions
        self.databaseGeneration = databaseGeneration
    }
}

extension DatabaseManager {
    // MARK: - Message Operations
    
    /// - Input: id, сессия, роль, контент, модель/провайдер, reasoning, usage, metadata.
    /// - Output: нет.
    /// - What: вставляет новое сообщение или обновляет его в прежнем чате.
    /// - Dependencies: `db`, `messages`, `UsageCapture`.
    package func insertMessage(
        id: String,
        sessionId: String,
        role: String,
        content: String,
        modelId: String? = nil,
        providerId: String? = nil,
        reasoning: String? = nil,
        usage: UsageCapture? = nil,
        metadata: String? = nil,
        // Round 40 audit: streaming messages re-save on every chunk and
        // must persist their real completion state. Hardcoding `true`
        // (found by MyCoderAPIServerSendAndWaitAPITests 2026-11-18) made
        // a mid-stream reload show an unfinished answer as finished.
        isFinished: Bool = true
    ) throws {
        guard let db = db else { throw DatabaseError.notInitialized }

        let now = Int64(Date().timeIntervalSince1970)
        // UPDATE-or-INSERT вместо INSERT OR REPLACE (F-R5-2): REPLACE удаляет
        // и вставляет заново — новый rowid и свежий created_at переставляли
        // строку в порядке (created_at,rowid), на котором стоит вся пагинация
        // и навигатор, а FTS-копия осиротевала (DELETE-триггер на REPLACE
        // не срабатывает). UPDATE сохраняет rowid и created_at; FTS ведёт
        // messages_au. Вставка — только для новых id. Если id уже
        // принадлежит другому чату, его PRIMARY KEY отклонит вставку:
        // чужая строка и её части не трогаются, без отдельного поиска.
        let setters: [SQLite.Setter] = [
            messageRole <- role,
            messageContent <- content,
            messageModelId <- modelId ?? usage?.modelID,
            messageProviderId <- providerId ?? usage?.providerID,
            messagePromptTokens <- usage.map { Int64($0.promptTokens) },
            messageCompletionTokens <- usage.map { Int64($0.completionTokens) },
            messageCostUsd <- usage?.costUSD,
            messageReasoning <- reasoning,
            messageMetadata <- metadata,
            messageIsFinished <- isFinished,
        ]
        let ownedRow = messages.filter(messageId == id && messageSessionId == sessionId)
        let updatedCount = try db.run(ownedRow.update(setters))
        if updatedCount == 0 {
            try db.run(messages.insert(
                messageId <- id,
                messageSessionId <- sessionId,
                messageRole <- role,
                messageContent <- content,
                messageCreatedAt <- now,
                messageModelId <- modelId ?? usage?.modelID,
                messageProviderId <- providerId ?? usage?.providerID,
                messagePromptTokens <- usage.map { Int64($0.promptTokens) },
                messageCompletionTokens <- usage.map { Int64($0.completionTokens) },
                messageCostUsd <- usage?.costUSD,
                messageReasoning <- reasoning,
                messageMetadata <- metadata,
                messageIsFinished <- isFinished
            ))
        }

        if usage != nil {
            try recalculateSessionUsage(id: sessionId)
        }
        // Update session timestamp
        try updateSessionTimestamp(id: sessionId)
    }

    /// Update the usage columns of an already-stored message (e.g. when usage
    /// arrives only after the initial insert, at stream finish). Returns true if
    /// a row was updated, false if no message with that id exists.
    @discardableResult
    /// - Input: `id` — String, `usage` — UsageCapture
    /// - Output: Bool
    /// - What: Update the usage columns of an already-stored message (e.g. when usage arrives only after the initial insert, at stream finish). Returns true if a row was updated, false if no message with that id exists.
    /// - Dependencies: `UsageCapture`, `DatabaseError.notInitialized`
    package func updateMessageTokens(id: String, usage: UsageCapture) throws -> Bool {
        guard let db = db else { throw DatabaseError.notInitialized }
        let row = messages.filter(messageId == id)
        let count = try db.run(row.update(
            messagePromptTokens <- Int64(usage.promptTokens),
            messageCompletionTokens <- Int64(usage.completionTokens),
            messageCostUsd <- usage.costUSD,
            messageModelId <- usage.modelID,
            messageProviderId <- usage.providerID
        ))
        if count > 0, let sessionId = try db.pluck(row.select(messageSessionId))?[messageSessionId] {
            try updateSessionTimestamp(id: sessionId)
            try recalculateSessionUsage(id: sessionId)
        }
        return count > 0
    }

    /// Recompute the displayed usage totals from this chat's assistant rows.
    /// - Input: `id` — session ID.
    /// - Output: none.
    /// - What: reads one aggregate row, not a Swift array of message rows.
    /// - Dependencies: SQLite aggregate queries, `updateSessionTimestamp`, `AppLog.append`.
    package func recalculateSessionUsage(id: String) throws {
        guard let db = db else { return }
        let sql = """
            SELECT COALESCE(SUM(COALESCE(prompt_tokens, 0) + COALESCE(completion_tokens, 0)), 0),
                   CAST(COALESCE(SUM(cost_usd), 0.0) AS REAL)
            FROM messages
            WHERE session_id = ? AND role = 'assistant'
        """
        // The integer SUM stays exact while representable. SQLite can promote
        // an overflowing per-row addition to REAL; don't persist a rounded
        // token total if that happens.
        guard let totals = try db.prepare(sql, id).failableNext(),
              totals.count == 2,
              let tokens = totals[0] as? Int64,
              let cost = totals[1] as? Double else {
            throw DatabaseError.invalidData
        }
        do {
            let count = try db.run(sessions.filter(sessionId == id).update(
                sessionTokensUsed <- tokens,
                sessionCostUsd <- cost
            ))
            if count > 0 {
                try updateSessionTimestamp(id: id)
            }
        } catch {
            AppLog.append("❌ recalculateSessionUsage failed for \(id): \(error)")
        }
    }

    /// - Input: id сессии, лимит и смещение от начала.
    /// - Output: записи сообщений в порядке отображения.
    /// - What: читает произвольное окно в порядке created_at+rowid.
    /// - Dependencies: `db`, `messages`, `DatabaseError`.
    package func getMessagesBySession(sessionId: String, limit: Int? = nil, offset: Int = 0) throws -> [MessageRecord] {
        try readMessageRows(sessionId: sessionId, limit: limit, offset: offset, newestFirst: false)
    }

    /// - Input: id сессии и размер хвоста.
    /// - Output: последние строки в порядке отображения (от старых к новым).
    /// - What: читает ограниченный хвост с конца индекса, не отсчитывая старые строки.
    /// - Dependencies: readMessageRows.
    package func getMessageTail(sessionId: String, take: Int) throws -> [MessageRecord] {
        guard take > 0 else { return [] }
        return Array(try readMessageRows(sessionId: sessionId, limit: take, offset: 0, newestFirst: true).reversed())
    }

    /// - Input: one positive bounded local opening tail.
    /// - Output: the same message records plus optional exact positional witness.
    /// - What: one SELECT in the existing order, explicitly including rowid;
    ///   the witness derives from those rows, not a follow-up query.
    /// - Dependencies: messageRowsQuery, decodeMessageRow.
    package func readPassiveOpeningTailRecords(sessionID: String, take: Int) throws
        -> (records: [MessageRecord], witness: LocalPassiveOpeningTailWitness?) {
        guard take > 0 else { return ([], nil) }
        guard let db else { throw DatabaseError.notInitialized }
        let databaseGeneration = preparedReceipt(for: db)
        let query = messageRowsQuery(sessionID: sessionID, limit: take, offset: 0, newestFirst: true)
            .select(messageRowID, messageId, messageSessionId, messageRole, messageContent,
                    messageCreatedAt, messageReasoning, messageIsFinished, messageModelId,
                    messageProviderId, messagePromptTokens, messageCompletionTokens, messageCostUsd,
                    messageMetadata)
        let rows = try SQLiteSafeQuery.rows(db.prepareRowIterator(query))
        var records: [MessageRecord] = []
        var positions: [LocalDisplayHistoryPosition] = []
        records.reserveCapacity(rows.count)
        positions.reserveCapacity(rows.count)
        for row in rows.reversed() {
            let record = decodeMessageRow(row)
            records.append(record)
            positions.append(.init(id: record.id, createdAt: row[messageCreatedAt], rowID: row[messageRowID]))
        }
        guard let databaseGeneration, preparedReceipt(for: db) == databaseGeneration,
              take <= 250, !positions.isEmpty, positions.count <= take,
              records.allSatisfy({ record in
                  record.sessionId.utf8.elementsEqual(sessionID.utf8)
                      && ["user", "assistant", "system"].contains(where: { record.role.utf8.elementsEqual($0.utf8) })
              }),
              positions.allSatisfy({ !$0.id.isEmpty }),
              Set(positions.map(\.id)).count == positions.count,
              zip(positions, positions.dropFirst()).allSatisfy({
                  $0.0.createdAt < $0.1.createdAt ||
                      ($0.0.createdAt == $0.1.createdAt && $0.0.rowID < $0.1.rowID)
              }) else { return (records, nil) }
        return (records, .init(sessionID: sessionID, limit: take, positions: positions,
                               databaseGeneration: databaseGeneration))
    }

    /// - Input: id сессии, окно чтения и направление обхода индекса.
    /// - Output: строки в порядке SQL-запроса.
    /// - What: оба направления используют один полный порядок created_at+rowid.
    /// - Dependencies: db, messages, DatabaseError.
    private func readMessageRows(sessionId: String, limit: Int?, offset: Int, newestFirst: Bool) throws -> [MessageRecord] {
        guard let db else { throw DatabaseError.notInitialized }
        let query = messageRowsQuery(sessionID: sessionId, limit: limit, offset: offset, newestFirst: newestFirst)
        return try SQLiteSafeQuery.rows(db.prepareRowIterator(query)).map(decodeMessageRow)
    }

    /// - Input: owned session, optional bounded limit, offset and direction.
    /// - Output: the existing ordered message query, without executing it.
    /// - What: passive opening adds rowid to its projection only; default SELECT * remains.
    /// - Dependencies: message table and stable created_at/rowid order.
    private func messageRowsQuery(sessionID: String, limit: Int?, offset: Int, newestFirst: Bool) -> Table {
        // created_at has one-second resolution; rowid keeps messages saved in
        // the same second in insertion order. Every paging query must use this
        // exact total order or a window boundary can skip a row.
        var query = messages.filter(messageSessionId == sessionID)
            .order(newestFirst ? messageCreatedAt.desc : messageCreatedAt.asc,
                   newestFirst ? messageRowID.desc : messageRowID.asc)
        if let limit {
            query = newestFirst ? query.limit(limit) : query.limit(limit, offset: offset)
        }
        return query
    }

    /// - Input: one existing typed SQLite message row.
    /// - Output: the identical canonical message record for either local reader.
    /// - What: preserves all record fields without further SQL or interpretation.
    /// - Dependencies: existing message column expressions.
    func decodeMessageRow(_ row: Row) -> MessageRecord {
        MessageRecord(
            id: row[messageId],
            sessionId: row[messageSessionId],
            role: row[messageRole],
            content: row[messageContent],
            createdAt: Date(timeIntervalSince1970: TimeInterval(row[messageCreatedAt])),
            reasoning: row[messageReasoning],
            isFinished: row[messageIsFinished],
            modelId: row[messageModelId],
            providerId: row[messageProviderId],
            promptTokens: row[messagePromptTokens].map { Int($0) },
            completionTokens: row[messageCompletionTokens].map { Int($0) },
            costUsd: row[messageCostUsd],
            metadata: row[messageMetadata]
        )
    }

    /// - Input: id, сообщение, тип, контент, tool-поля, порядок.
    /// - Output: нет.
    /// - What: вставляет часть сообщения.
    /// - Dependencies: `db`, `messageParts`.
    package func insertMessagePart(
        id: String,
        messageId: String,
        type: String,
        content: String? = nil,
        toolName: String? = nil,
        toolArgs: String? = nil,
        toolResult: String? = nil,
        toolCallId: String? = nil,
        sequenceOrder: Int
    ) throws {
        guard let db = db else { throw DatabaseError.notInitialized }

        // Part IDs are global in this database, although the same provider
        // call ID can recur in another message. Match the existing owner in
        // the same SQLite statement; REPLACE would silently delete its part.
        let sql = """
            INSERT INTO message_parts(
                id, message_id, type, content, tool_name, tool_args, tool_result, tool_call_id, sequence_order
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                type = excluded.type, content = excluded.content, tool_name = excluded.tool_name,
                tool_args = excluded.tool_args, tool_result = excluded.tool_result,
                tool_call_id = excluded.tool_call_id, sequence_order = excluded.sequence_order
            WHERE message_parts.message_id = excluded.message_id
            RETURNING 1
            """
        let statement = try db.prepare(sql, id, messageId, type, content, toolName, toolArgs, toolResult,
                                       toolCallId, Int64(sequenceOrder))
        // No RETURNING row means the conflicting owner was left untouched.
        // Throw so DatabaseBridge rolls back the body and all part changes.
        guard try !SQLiteSafeQuery.rows(statement).isEmpty else {
            throw DatabaseError.duplicateEntry
        }
    }

    /// Delete all stored parts of a message: a message is re-saved on every
    /// update, so stale part rows (removed from the in-memory set) must not
    /// survive alongside the fresh insert.
    /// - Input: `messageId` — String
    /// - Output: нет
    /// - What: Delete all stored parts of a message: a message is re-saved on every update, so stale part rows (removed from the in-memory set) must not survive alongside the fresh insert.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func deleteMessageParts(messageId: String) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.run(messageParts.filter(partMessageId == messageId).delete())
    }

    /// Delete one message row and its parts from the global store. Used when
    /// a message is moved into the owning project database.
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: deletes one message and its parts in a single transaction.
    /// - Dependencies: `DatabaseError.notInitialized`, SQLite.
    package func deleteMessage(id: String) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.transaction {
            // Explicit parent deletion authorizes removing only that parent
            // ledger before the dependent parts; no generic write permit.
            try db.run("""
                DELETE FROM ordinary_wire_ledger
                WHERE assistant_id=? COLLATE BINARY AND assistant_rowid IN
                  (SELECT rowid FROM messages WHERE id=? COLLATE BINARY AND role='assistant')
                """, id, id)
            try db.run(messageParts.filter(partMessageId == id).delete())
            try db.run(messages.filter(messageId == id).delete())
        }
    }

    /// - Input: id сообщения.
    /// - Output: части в порядке sequence.
    /// - What: фильтрует и сортирует по partSequenceOrder.
    /// - Dependencies: `db`, `messageParts`, `DatabaseError`.
    package func getMessageParts(messageId: String) throws -> [MessagePartRecord] {
        guard let db = db else { throw DatabaseError.notInitialized }

        let query = messageParts.filter(partMessageId == messageId).order(partSequenceOrder.asc)
        
        var results: [MessagePartRecord] = []
        for row in try SQLiteSafeQuery.rows(db.prepareRowIterator(query)) {
            results.append(MessagePartRecord(
                id: row[partId],
                messageId: row[partMessageId],
                type: row[partType],
                content: row[partContent],
                toolName: row[partToolName],
                toolArgs: row[partToolArgs],
                toolResult: row[partToolResult],
                toolCallId: row[partToolCallId],
                sequenceOrder: Int(row[partSequenceOrder])
            ))
        }
        return results
    }

    /// Полные части сразу многих сообщений без текста результатов тулов —
    /// для ленивой догрузки при раскрытии спойлера (книга: слоистая
    /// загрузка чата). Пакетно, чтобы не делать запрос на сообщение.
    ///
    /// - Input: `messageIds` и, для видимого чата, обязательный id его сессии.
    /// - Output: «id сообщения → части в порядке sequence_order».
    /// - What: тот же набор колонок, что у lite, но с полным content и
    ///   tool_args; tool_result остаётся метаданными (его грузит
    ///   `hydrateToolResults`).
    /// - Dependencies: SQLite, `SQLiteSafeQuery`; пачки по 400 id.
    package func getMessagePartsFull(messageIds: [String],
                                     ownedBySession sessionID: String? = nil) throws -> [String: [MessagePartRecord]] {
        try queryMessageParts(messageIds: messageIds, sessionID: sessionID, includeToolResults: false)
    }

    /// - Input: exported history message IDs and the exact chat owning the snapshot.
    /// - Output: ordered full parts with stored results only from that chat.
    /// - What: includes tool payloads in one owner-filtered query per chunk, not a global call-ID lookup.
    /// - Dependencies: queryMessageParts.
    package func getOwnedMessagePartsForExport(messageIds: [String],
                                               sessionID: String) throws -> [String: [MessagePartRecord]] {
        guard !sessionID.isEmpty else { return [:] }
        return try queryMessageParts(messageIds: messageIds, sessionID: sessionID, includeToolResults: true)
    }

    /// - Input: message IDs, optional owner, and whether to include stored tool result text.
    /// - Output: full records keyed by message ID and ordered by sequence.
    /// - What: keeps the standard projection result-free; only an owner-scoped export requests result text.
    /// - Dependencies: SQLite, SQLiteSafeQuery; batches of 400 IDs.
    private func queryMessageParts(messageIds: [String], sessionID: String?,
                                   includeToolResults: Bool) throws -> [String: [MessagePartRecord]] {
        guard let db = db else { throw DatabaseError.notInitialized }
        let unique = Array(Set(messageIds))
        guard !unique.isEmpty else { return [:] }
        var grouped: [String: [MessagePartRecord]] = [:]
        let toolResultColumn = includeToolResults && sessionID != nil ? "tool_result" : "NULL AS tool_result"
        var start = 0
        while start < unique.count {
            let chunk = Array(unique[start..<min(start + 400, unique.count)])
            start += chunk.count
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            // A row retained by a chat after a database change must not
            // read a message that no longer belongs to that chat.
            let ownerFilter = sessionID == nil ? "" :
                "AND EXISTS (SELECT 1 FROM messages AS owner WHERE owner.id = message_parts.message_id AND owner.session_id = ?)"
            let sql = """
                SELECT id, message_id, type, content, tool_name, tool_args,
                       \(toolResultColumn), tool_call_id, sequence_order
                FROM message_parts
                WHERE message_id IN (\(placeholders)) \(ownerFilter)
                ORDER BY message_id, sequence_order ASC
            """
            let bindings = chunk + (sessionID.map { [$0] } ?? [])
            for row in try SQLiteSafeQuery.rows(db.prepare(sql, bindings)) {
                guard let id = row[0] as? String, let messageId = row[1] as? String else { continue }
                grouped[messageId, default: []].append(MessagePartRecord(
                    id: id,
                    messageId: messageId,
                    type: (row[2] as? String) ?? "",
                    content: row[3] as? String,
                    toolName: row[4] as? String,
                    toolArgs: row[5] as? String,
                    toolResult: row[6] as? String,
                    toolCallId: row[7] as? String,
                    sequenceOrder: (row[8] as? Int64).map(Int.init) ?? 0
                ))
            }
        }
        return grouped
    }
    
    // MARK: - Navigator index and window paging

    /// Lightweight index of every user message in a session: id + only the
    /// first `prefixLength` characters. A megabyte paste is never read just to
    /// draw a 100-character navigator tooltip. The truncation flag measures
    /// only `prefixLength + 1` characters: `length(content)` walked every
    /// character of every user message on each chat open (owner 2026-12-13).
    ///
    /// - Parameters:
    ///   - sessionIdValue: chat session id.
    ///   - prefixLength: stored character budget (must exceed the preview).
    /// - Returns: rows in the same total order as history paging.
    /// - Input: `sessionIdValue` — String, `prefixLength` — Int
    /// - Output: [UserMessageIndexRecord]
    /// - What: Lightweight index of every user message in a session: id + only the first `prefixLength` characters. A megabyte paste is never read just to draw a 100-character navigator tooltip. The truncation flag measures only `prefixLength + 1` characters: `length(content)` walked every character of every user message on each chat open (owner 2026-12-13).
    /// - Dependencies: `UserMessageIndexLogic.storedPrefixLength`, `UserMessageIndexRecord`, `DatabaseError.notInitialized`, `SELECT`, `FROM`, `WHERE`
    package func getUserMessageIndex(
        sessionId sessionIdValue: String,
        prefixLength: Int = UserMessageIndexLogic.storedPrefixLength
    ) throws -> [UserMessageIndexRecord] {
        guard let db = db else { throw DatabaseError.notInitialized }
        let sql = """
            SELECT id, substr(content, 1, ?), length(substr(content, 1, ?)) > ?, created_at
            FROM messages
            WHERE session_id = ? AND role = 'user' AND content != ''
            ORDER BY created_at ASC, rowid ASC
        """
        let rows = try SQLiteSafeQuery.rows(db.prepare(
            sql,
            [prefixLength, prefixLength + 1, prefixLength, sessionIdValue]
        ))
        return rows.compactMap { row in
            guard let id = row[0] as? String else { return nil }
            let prefix = (row[1] as? String) ?? ""
            let truncated = (row[2] as? Int64) == 1
            return UserMessageIndexRecord(
                id: id,
                contentPrefix: prefix,
                isTruncated: truncated,
                recordedAt: (row[3] as? Int64).map { Date(timeIntervalSince1970: TimeInterval($0)) }
            )
        }
    }

    /// How many user messages with visible text precede `index` in the
    /// session's total order. Used to number the navigator when a middle
    /// window is loaded instead of the tail.
    ///
    /// - Parameters:
    ///   - sessionIdValue: chat session id.
    ///   - index: 0-based position in display order.
    /// - Returns: user-message count before that position.
    /// - Input: `sessionIdValue` — String, `index` — Int
    /// - Output: Int
    /// - What: How many user messages with visible text precede `index` in the session's total order. Used to number the navigator when a middle window is loaded instead of the tail.
    /// - Dependencies: `DatabaseError.notInitialized`, `SELECT`, `COUNT`, `FROM`, `WHERE`, `ORDER`
    package func countUserMessagesBefore(
        sessionId sessionIdValue: String,
        index: Int
    ) throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        guard index > 0 else { return 0 }
        let sql = """
            SELECT COUNT(*) FROM (
                SELECT role, content FROM messages
                WHERE session_id = ?
                ORDER BY created_at ASC, rowid ASC
                LIMIT ?
            ) WHERE role = 'user' AND content != ''
        """
        let value = try db.scalar(sql, [sessionIdValue, index])
        return (value as? Int64).map(Int.init) ?? 0
    }

    /// 0-based display position of one message in its chat, or nil when it is absent there.
    ///
    /// - Parameters:
    ///   - sessionIdValue: chat session id.
    ///   - messageID: target message id.
    /// - Returns: position in the chat’s `created_at, rowid` total order.
    /// - Input: `sessionIdValue` — String, `messageID` — String
    /// - Output: Int?
    /// - What: 0-based display position of one message, or nil when it does not exist.
    /// - Dependencies: `DatabaseError.notInitialized`, `SELECT`, `COUNT`, `FROM`, `WHERE`, `AND`
    package func messagePosition(
        sessionId sessionIdValue: String,
        messageID: String
    ) throws -> Int? {
        guard let db = db else { throw DatabaseError.notInitialized }
        // Require the target row to belong to this chat. Resolve its rank in
        // the same statement, using the same (created_at, rowid) order as paging.
        let sql = """
            SELECT (
                SELECT COUNT(*) FROM messages AS earlier
                WHERE earlier.session_id = target.session_id AND earlier.created_at < target.created_at
            ) + (
                SELECT COUNT(*) FROM messages AS tied
                WHERE tied.session_id = target.session_id AND tied.created_at = target.created_at
                  AND tied.rowid < target.rowid
            )
            FROM messages AS target
            WHERE target.id = ? AND target.session_id = ?
        """
        let value = try db.scalar(sql, [messageID, sessionIdValue])
        return (value as? Int64).map(Int.init)
    }

    // MARK: - Full-Text Search
    
    /// - Input: запрос и лимит.
    /// - Output: id сообщений из FTS.
    /// - What: ищет по messages_fts и ограничивает число.
    /// - Dependencies: `db`, `messages_fts`, `DatabaseError`.
    package func searchMessages(query: String, limit: Int = 50) throws -> [String] {
        guard let db = db else { throw DatabaseError.notInitialized }
        
        let sql = """
            SELECT messages.id FROM messages_fts
            JOIN messages ON messages.rowid = messages_fts.rowid
            WHERE messages_fts MATCH ?
            ORDER BY rank
            LIMIT ?
        """
        
        var messageIds: [String] = []
        for row in try SQLiteSafeQuery.rows(db.prepare(sql, [query, limit])) {
            if let id = row[0] as? String {
                messageIds.append(id)
            }
        }
        return messageIds
    }
}
