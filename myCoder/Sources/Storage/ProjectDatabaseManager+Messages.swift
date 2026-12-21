import Foundation
import SQLite
import MyCoderCore

extension ProjectDatabaseManager {
    // MARK: - Message Operations

    /// - Input: id, сессия, роль, контент, модель/провайдер, reasoning, finished, usage, дата.
    /// - Output: нет.
    /// - What: вставляет сообщение в БД проекта.
    /// - Dependencies: `db`, `messages`, `UsageCapture`, `touch`.
    package func insertMessage(
        id: String,
        sessionId sessionIdValue: String,
        role: String,
        content: String,
        modelId: String? = nil,
        providerId: String? = nil,
        reasoning: String? = nil,
        isFinished: Bool = true,
        usage: UsageCapture? = nil,
        createdAt: Date? = nil
    ) throws {
        touch()
        let now = Int64(createdAt?.timeIntervalSince1970 ?? Date().timeIntervalSince1970)
        // UPDATE-or-INSERT вместо INSERT OR REPLACE (F-R5-2): REPLACE
        // переставлял строку в порядке (created_at,rowid) и осиротевал
        // FTS-копию. UPDATE сохраняет rowid и created_at (явный createdAt
        // импорта применяется только при вставке новой строки);
        // FTS ведёт messages_au.
        // A history import may update an existing message only in its chat.
        let setters: [SQLite.Setter] = [
            messageRole <- role,
            messageContent <- content,
            messageModelId <- modelId ?? usage?.modelID,
            messageProviderId <- providerId ?? usage?.providerID,
            messagePromptTokens <- usage.map { Int64($0.promptTokens) },
            messageCompletionTokens <- usage.map { Int64($0.completionTokens) },
            messageCostUsd <- usage?.costUSD,
            messageReasoning <- reasoning,
            messageIsFinished <- isFinished,
        ]
        let ownedMessage = messages.filter(messageId == id && messageSessionId == sessionIdValue)
        let updatedCount = try db.run(ownedMessage.update(setters))
        if updatedCount == 0 {
            try db.run(messages.insert(
                messageId <- id,
                messageSessionId <- sessionIdValue,
                messageRole <- role,
                messageContent <- content,
                messageCreatedAt <- now,
                messageModelId <- modelId ?? usage?.modelID,
                messageProviderId <- providerId ?? usage?.providerID,
                messagePromptTokens <- usage.map { Int64($0.promptTokens) },
                messageCompletionTokens <- usage.map { Int64($0.completionTokens) },
                messageCostUsd <- usage?.costUSD,
                messageReasoning <- reasoning,
                messageIsFinished <- isFinished
            ))
        }
        if usage != nil {
            try recalculateSessionUsage(id: sessionIdValue)
        }
        try updateSessionTimestamp(id: sessionIdValue)
    }

    /// Update usage columns of an already-stored message. Returns true if a row
    /// was updated. No-op (returns false) when the message id is unknown.
    @discardableResult
    /// - Input: `id` — String, `usage` — UsageCapture
    /// - Output: Bool
    /// - What: Update usage columns of an already-stored message. Returns true if a row was updated. No-op (returns false) when the message id is unknown.
    /// - Dependencies: `UsageCapture`
    package func updateMessageTokens(id: String, usage: UsageCapture) throws -> Bool {
        touch()
        let row = messages.filter(messageId == id)
        let count = try db.run(row.update(
            messagePromptTokens <- Int64(usage.promptTokens),
            messageCompletionTokens <- Int64(usage.completionTokens),
            messageCostUsd <- usage.costUSD,
            messageModelId <- usage.modelID,
            messageProviderId <- usage.providerID
        ))
        if count > 0, let sid = try db.pluck(row.select(messageSessionId))?[messageSessionId] {
            try updateSessionTimestamp(id: sid)
            try recalculateSessionUsage(id: sid)
        }
        return count > 0
    }

    /// Recompute and persist `tokens_used` / `cost_usd` for a session from its
    /// assistant messages. Call after any message usage change.
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Recompute and persist `tokens_used` / `cost_usd` for a session from its assistant messages. Call after any message usage change.
    /// - Dependencies: `SQLiteSafeQuery.rows`
    package func recalculateSessionUsage(id: String) throws {
        var tokens: Int64 = 0
        var cost: Double = 0
        var hasCost = false
        for row in try SQLiteSafeQuery.rows(db.prepareRowIterator(
            messages.select(messagePromptTokens, messageCompletionTokens, messageCostUsd)
                .filter(messageSessionId == id && messageRole == "assistant"))) {
            tokens += (row[messagePromptTokens] ?? 0) + (row[messageCompletionTokens] ?? 0)
            if let c = row[messageCostUsd] {
                cost += c
                hasCost = true
            }
        }
        let _ = try db.run(sessions.filter(sessionId == id).update(
            sessionTokensUsed <- tokens,
            sessionCostUsd <- hasCost ? cost : 0
        ))
    }

    /// Read per-message usage data points for statistics from this project DB.
    /// - Input: нет
    /// - Output: [UsageDataPoint]
    /// - What: Read per-message usage data points for statistics from this project DB.
    /// - Dependencies: `UsageDataPoint`, `SQLiteSafeQuery.rows`, `TimeInterval`
    package func usageDataPoints() throws -> [UsageDataPoint] {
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

    /// - Input: id сессии, лимит, смещение.
    /// - Output: записи сообщений в порядке создания.
    /// - What: фильтрует по сессии, применяет limit/offset.
    /// - Dependencies: `db`, `messages`, `touch`.
    package func getMessages(sessionId sessionIdValue: String, limit: Int? = nil, offset: Int = 0) throws -> [ProjectMessageRecord] {
        touch()
        var query = messages.filter(messageSessionId == sessionIdValue).order(messageCreatedAt.asc)
        if let limit {
            query = query.limit(limit, offset: offset)
        }
        return try SQLiteSafeQuery.rows(db.prepareRowIterator(query)).map { row in
            ProjectMessageRecord(
                id: row[messageId],
                sessionId: row[messageSessionId],
                role: row[messageRole],
                content: row[messageContent],
                createdAt: Date(timeIntervalSince1970: TimeInterval(row[messageCreatedAt])),
                reasoning: row[messageReasoning],
                isFinished: row[messageIsFinished]
            )
        }
    }

    /// - Input: id, сообщение, тип, контент, tool-поля, порядок.
    /// - Output: нет.
    /// - What: вставляет часть сообщения в БД проекта.
    /// - Dependencies: `db`, `messageParts`, `touch`.
    package func insertMessagePart(
        id: String,
        messageId messageIdValue: String,
        type: String,
        content: String? = nil,
        toolName: String? = nil,
        toolArgs: String? = nil,
        toolResult: String? = nil,
        toolCallId: String? = nil,
        sequenceOrder: Int
    ) throws {
        touch()
        let setters: [SQLite.Setter] = [
            partType <- type,
            partContent <- content,
            partToolName <- toolName,
            partToolArgs <- toolArgs,
            partToolResult <- toolResult,
            partToolCallId <- toolCallId,
            partSequenceOrder <- Int64(sequenceOrder)
        ]
        let ownedPart = messageParts.filter(partId == id && partMessageId == messageIdValue)
        if try db.run(ownedPart.update(setters)) == 0 {
            // The primary key rejects unrelated physical ID collisions.
            // Compatible legacy call ID reuse is resolved before this write.
            try db.run(messageParts.insert([partId <- id, partMessageId <- messageIdValue] + setters))
        }
    }

    /// Delete all stored parts of a message: a message is re-saved on every
    /// update, so stale part rows (removed from the in-memory set) must not
    /// survive alongside the fresh insert.
    /// - Input: `messageIdValue` — String
    /// - Output: нет
    /// - What: Delete all stored parts of a message: a message is re-saved on every update, so stale part rows (removed from the in-memory set) must not survive alongside the fresh insert.
    /// - Dependencies: нет
    package func deleteMessageParts(messageId messageIdValue: String) throws {
        touch()
        try db.run(messageParts.filter(partMessageId == messageIdValue).delete())
    }

    /// - Input: id сообщения.
    /// - Output: части в порядке sequence.
    /// - What: фильтрует и маппит строки в `ProjectMessagePartRecord`.
    /// - Dependencies: `db`, `messageParts`, `SQLiteSafeQuery`, `touch`.
    package func getMessageParts(messageId messageIdValue: String) throws -> [ProjectMessagePartRecord] {
        touch()
        let query = messageParts.filter(partMessageId == messageIdValue).order(partSequenceOrder.asc)
        return try SQLiteSafeQuery.rows(db.prepareRowIterator(query)).map { row in
            ProjectMessagePartRecord(
                id: row[partId],
                messageId: row[partMessageId],
                type: row[partType],
                content: row[partContent],
                toolName: row[partToolName],
                toolArgs: row[partToolArgs],
                toolResult: row[partToolResult],
                toolCallId: row[partToolCallId],
                sequenceOrder: Int(row[partSequenceOrder])
            )
        }
    }
}
