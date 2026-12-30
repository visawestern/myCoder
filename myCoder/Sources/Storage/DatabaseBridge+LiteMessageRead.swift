import Foundation
import SQLite
import MyCoderCore

/// Canonical lite rows and a read-only origin witness from the same tail
/// query. Nil witness is ordinary canonical display, not a failed load.
package struct PassiveOpeningTailRead: Sendable {
    package let messages: [Message]
    package let witness: LocalPassiveOpeningTailWitness?
}

extension DatabaseBridge {
    /// - Input: сессия и окно; takeTail выбирает ограниченное чтение с конца.
    /// - Output: лайт-строки в порядке отображения.
    /// - What: оба пути применяют одинаковую пакетную проекцию частей.
    /// - Dependencies: DatabaseManager, MessageMetadataCodec.
    func loadLiteMessageRows(sessionId: String, limit: Int?, offset: Int, takeTail: Bool) -> [Message] {
        do {
            let records: [MessageRecord]
            if takeTail, let limit {
                records = try db.getMessageTail(sessionId: sessionId, take: limit)
            } else {
                records = try db.getMessagesBySession(sessionId: sessionId, limit: limit, offset: offset)
            }
            return decodeLiteMessageRows(records, sessionId: sessionId).messages
        } catch {
           AppLog.append("❌ Failed to load messages: \(error)")
            return []
        }
    }

    /// - Input: positive initial local message limit and owning session.
    /// - Output: identical lite rows and optional exact positional witness.
    /// - What: the existing two batched SELECTs only; no second extent query.
    ///   A failed parts read keeps the canonical fallback and withholds proof.
    /// - Dependencies: readPassiveOpeningTailRecords, decodeLiteMessageRows.
    package func loadPassiveOpeningTail(sessionId: String, take: Int) -> PassiveOpeningTailRead {
        guard take > 0 else { return .init(messages: [], witness: nil) }
        do {
            let result = try db.readPassiveOpeningTailRecords(sessionID: sessionId, take: take)
            let decoded = decodeLiteMessageRows(result.records, sessionId: sessionId)
            // The ordinary reader already uses two statements. If a reset
            // replaced the connection between them, preserve the canonical
            // fallback but never authorize passive hiding from mixed reads.
            let witness = result.witness.flatMap {
                decoded.partsReadSucceeded && db.startupReadReceipt == $0.databaseGeneration ? $0 : nil
            }
            return .init(messages: decoded.messages, witness: witness)
        } catch {
            AppLog.append("❌ Failed to load messages: \(error)")
            return .init(messages: [], witness: nil)
        }
    }

    /// - Input: actual current persisted interval and its matching issued local predecessor receipt.
    /// - Output: the original normal lite page or nil; never a positional fallback.
    /// - What: record and owned parts payloads are read in the SAME exact
    ///   prepared owner/generation/write snapshot. A newer epoch, malformed
    ///   typed record/part, foreign owner or mismatched page denies the read.
    /// - Dependencies: strict snapshot, issued IDs, unchanged canonical lite decoder.
    package func loadPassiveOrdinaryPredecessorPage(
        sessionId: String, interval: PassiveVisualHistoryInterval,
        receipt: PassiveVisualHistoryOrdinaryNavigationReceipt
    ) -> (messages: [Message], hasMore: Bool)? {
        guard sessionId.utf8.elementsEqual(interval.sessionID.utf8),
              receipt.exact.intervalID == interval.intervalID else { return nil }
        let read: [Message]?? = AppLog.attempt("Read exact local ordinary predecessor page") {
            try db.withPassiveVisualSnapshot(generation: interval.generation, requiredStamp: interval.readStamp) { connection, _ in
                guard let records = try db.readPassiveOrdinaryPageRecords(
                    connection: connection, interval: interval, receipt: receipt) else { return nil }
                let decoded = decodeLiteMessageRows(records, sessionId: sessionId, strictConnection: connection)
                guard decoded.partsReadSucceeded, decoded.messages.count == receipt.rowCount,
                      zip(decoded.messages, receipt.predecessorIDs).allSatisfy({
                          $0.0.id.utf8.elementsEqual($0.1.utf8)
                      }) else { return nil }
                return decoded.messages
            }
        }
        guard let messages = read ?? nil,
              (try? db.isPassiveVisualHistoryCurrent(interval)) == true // best-effort: changed or unreadable write epoch cannot authorize a strict local page
        else { return nil }
        return (messages, receipt.residentWindowStart > receipt.rowCount)
    }

    /// - Input: One already requested page and its immutable interval.
    /// - Output: Same lite parts, status and metadata as the live feed, or nil on any mismatch.
    /// - What: Materialize only rows approaching the viewport, without inserting into MessageStore.
    /// - Dependencies: Strict SQLite epoch and the ordinary batched parts decoder.
    package func inlineHistoryMessages(interval: PassiveVisualHistoryInterval,
                                       receipts: [PassiveVisualHistoryRowReceipt]) throws -> [Message]? {
        try db.withPassiveVisualSnapshot(generation: interval.generation, requiredStamp: interval.readStamp) {
            connection, _ in
            guard let records = try db.inlineRecords(connection, interval: interval, receipts: receipts) else { return nil }
            let decoded = decodeLiteMessageRows(records, sessionId: interval.sessionID,
                strictConnection: connection, strictInlineText: true)
            return decoded.partsReadSucceeded ? decoded.messages : nil
        }
    }

    /// - Input: existing message records and owning chat.
    /// - Output: identical lite message rows and whether the parts read succeeded.
    /// - What: one existing batched parts SELECT and shared canonical decoding.
    /// - Dependencies: getMessagePartsForHistoryDisplay, metadata and lite part conversion.
    private func decodeLiteMessageRows(_ records: [MessageRecord], sessionId: String,
                                       strictConnection: Connection? = nil, strictInlineText: Bool = false)
        -> (messages: [Message], partsReadSucceeded: Bool) {
        // Одним пакетом на всё окно, а не запросом на каждое сообщение.
        let readParts: [String: [HistoryDisplayMessagePart]]?
        if let strictConnection {
            readParts = try? db.getMessagePartsForHistoryDisplay( // best-effort: strict owner/snapshot/typed parts denial means no canonical page, never a synthetic fallback
                messageIds: records.map(\.id), connection: strictConnection, ownedBySessionID: sessionId,
                    strictInlineText: strictInlineText)
            guard readParts != nil else { return ([], false) }
        } else {
            readParts = AppLog.attempt("Load message parts of \(sessionId)") {
                try db.getMessagePartsForHistoryDisplay(messageIds: records.map(\.id))
            }
        }
        let partsByMessage = readParts ?? [:]
        let messages = records.map { record in
            let liteParts = partsByMessage[record.id] ?? []
            let metadata = MessageMetadataCodec.decode(record.metadata)
            var parts: [MessagePartContent] = []
            var toolResultMeta: [String: ToolResultMeta] = [:]
            for lite in liteParts {
                if lite.type == "tool_call" {
                    let callID = (lite.toolCallId?.isEmpty == false ? lite.toolCallId : lite.id) ?? lite.id
                    toolResultMeta[callID] = ToolResultMeta(
                        callID: callID,
                        hasStoredResult: lite.hasToolResult,
                        length: lite.toolResultLength
                    )
                }
                parts.append(convertLitePartFields(lite))
            }
            var message = Message(
                id: record.id,
                role: stringToRole(record.role),
                content: record.content,
                isStreaming: false,
                parts: parts,
                reasoning: record.reasoning ?? "",
                isFinished: record.isFinished,
                wasInterrupted: metadata.wasInterrupted,
                sendInfo: metadata.sendInfo,
                recordedLocalPreparationAttempts: record.role == "assistant" ? metadata.recordedLocalPreparationAttempts : nil,
                contextSummary: metadata.contextSummary,
                toolResultMeta: toolResultMeta,
                directWaitingProviderText: metadata.directWaitingProviderText
            )
            message.litePartRecordIDs = liteParts.map(\.id)
            if toolResultMeta.values.contains(where: \.hasStoredResult) {
                message.liteToolResultSnapshotID = UUID()
            }
            return message
        }
        return (messages, readParts != nil)
    }

    /// Конвертировать lite-запись части в MessagePartContent. Результат
    /// тула всегда приходит как nil (текст подгружается лениво), флаг
    /// наличия уходит в `Message.toolResultMeta`.
    /// - Input: `lite` — HistoryDisplayMessagePart
    /// - Output: MessagePartContent
    /// - What: Конвертировать lite-запись части в MessagePartContent. Результат тула всегда приходит как nil (текст подгружается лениво), флаг наличия уходит в `Message.toolResultMeta`.
    /// - Dependencies: `HistoryDisplayMessagePart`, `MessagePartContent`, `JSONSerialization.jsonObject`, `JSONDecoder`, `ContextAssemblyReport.self`
    private func convertLitePartFields(_ lite: HistoryDisplayMessagePart) -> MessagePartContent {
        switch lite.type {
        case "text":
            return .text(lite.content ?? "")
        case "reasoning":
            return .reasoning(lite.content ?? "")
        case "tool_call":
            // Старые текстовые вызовы используют сохранённый ID части,
            // если логический ID не записан.
            let effectiveCallID = (lite.toolCallId?.isEmpty == false) ? lite.toolCallId : lite.id
            return .toolCall(
                name: lite.toolName ?? "",
                args: lite.toolArgs ?? "{}",
                result: nil,
                callID: effectiveCallID
            )
        case "step_start":
            return .stepStart
        case "step_finish":
            return .stepFinish
        case "image":
            if let content = lite.content {
                let parts = content.split(separator: "|", maxSplits: 1)
                let mimeType = parts.count > 0 ? String(parts[0]) : "image/png"
                let base64 = parts.count > 1 ? String(parts[1]) : ""
                return .image(base64: base64, mimeType: mimeType)
            }
            // Тяжёлая картинка не читалась: часть остаётся картинкой-пустышкой,
            // чтобы догрузка знала, что именно вернуть.
            return .image(base64: "", mimeType: "image/png")
        case "route_info":
            if let content = lite.content,
               let data = content.data(using: .utf8),
               let chips = AppLog.attempt("Decode route chips",
                                          { try JSONSerialization.jsonObject(with: data) }) as? [String] {
                return .routeInfo(chips: chips)
            }
            return .routeInfo(chips: [])
        case "compiled_context":
            return .compiledContext(lite.content ?? "")
        case "orchestrator_note":
            return .orchestratorNote(lite.content ?? "")
        case "context_assembly":
            if let content = lite.content,
               let data = content.data(using: .utf8),
               let report = AppLog.attempt("Decode context assembly report", {
                   try JSONDecoder().decode(ContextAssemblyReport.self, from: data)
               }) {
                return .contextAssembly(report)
            }
            return .text("")
        default:
            return .text("")
        }
    }

}
