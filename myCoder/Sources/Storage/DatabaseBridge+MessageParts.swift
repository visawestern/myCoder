import Foundation
import MyCoderCore

extension DatabaseBridge {
    /// Сохранить часть сообщения через переданный project database inserter.
    /// - Input: `part` — MessagePartContent, `messageId` — String, `sequenceOrder` — Int, `insert` — MessagePartInserter
    /// - Output: нет
    /// - What: Сохранить часть сообщения через переданный project database inserter.
    /// - Dependencies: `MessagePartContent`, `MessagePartInserter`, `JSONSerialization.data`, `JSONEncoder`
    package func saveMessagePart(
        _ part: MessagePartContent,
        messageId: String,
        sequenceOrder: Int,
        insert: MessagePartInserter
    ) throws {
        // Physical identity is separate from a provider's logical call ID:
        // providers can issue the same call ID in different messages or slots.
        // Other part types retain their existing deterministic IDs.
        let partId: String
        switch part {
        case .toolCall(_, _, _, let callId):
            if let callId {
                partId = StoredToolPartIdentity.scoped(messageID: messageId, callID: callId, slot: sequenceOrder)
            } else {
                partId = "\(messageId)-tool-\(sequenceOrder)"
            }
        case .routeInfo:
            partId = "\(messageId)-route-\(sequenceOrder)"
        case .text(let text):
            partId = "\(messageId)-text-\(text.hashValue)-\(sequenceOrder)"
        case .reasoning(let text):
            partId = "\(messageId)-reasoning-\(text.hashValue)-\(sequenceOrder)"
        case .stepStart:
            partId = "\(messageId)-step-start-\(sequenceOrder)"
        case .stepFinish:
            partId = "\(messageId)-step-finish-\(sequenceOrder)"
        case .image(let base64, _):
            partId = "\(messageId)-image-\(base64.hashValue)-\(sequenceOrder)"
        case .compiledContext(let text):
            partId = "\(messageId)-compiled-context-\(text.hashValue)-\(sequenceOrder)"
        case .orchestratorNote(let text):
            partId = "\(messageId)-orchestrator-note-\(text.hashValue)-\(sequenceOrder)"
        case .contextAssembly:
            partId = "\(messageId)-context-assembly-\(sequenceOrder)"
        }

        switch part {
        case .text(let text):
            try insert(partId, messageId, "text", text, nil, nil, nil, nil, sequenceOrder)

        case .reasoning(let text):
            try insert(partId, messageId, "reasoning", text, nil, nil, nil, nil, sequenceOrder)

        case .toolCall(let name, let args, let result, let callId):
            try insert(partId, messageId, "tool_call", nil, name, args, result, callId, sequenceOrder)

        case .stepStart:
            try insert(partId, messageId, "step_start", nil, nil, nil, nil, nil, sequenceOrder)

        case .stepFinish:
            try insert(partId, messageId, "step_finish", nil, nil, nil, nil, nil, sequenceOrder)

        case .image(let base64, let mimeType):
            try insert(partId, messageId, "image", "\(mimeType)|\(base64)", nil, nil, nil, nil, sequenceOrder)

        case .routeInfo(let chips):
            let data = AppLog.attempt("Encode route chips of \(messageId)") {
                try JSONSerialization.data(withJSONObject: chips, options: [])
            } ?? Data("[]".utf8)
            try insert(partId, messageId, "route_info",
                       String(data: data, encoding: .utf8) ?? "[]",
                       nil, nil, nil, nil, sequenceOrder)

        case .compiledContext(let text):
            try insert(partId, messageId, "compiled_context", text,
                       nil, nil, nil, nil, sequenceOrder)

        case .orchestratorNote(let text):
            try insert(partId, messageId, "orchestrator_note", text,
                       nil, nil, nil, nil, sequenceOrder)

        case .contextAssembly(let report):
            let data = AppLog.attempt("Encode context assembly report of \(messageId)") {
                try JSONEncoder().encode(report)
            } ?? Data("{}".utf8)
            try insert(partId, messageId, "context_assembly",
                       String(data: data, encoding: .utf8) ?? "{}",
                       nil, nil, nil, nil, sequenceOrder)
        }
    }
    
    /// Delete one message (with its parts) from the program database. Used to
    /// roll back a compaction summary: the summary is a real message, so the
    /// rollback has to remove it from the store as well.
    /// - Input: `id` — String
    /// - Output: true only after the transaction commits.
    /// - What: Delete one message (with its parts) from the program database. Used to roll back a compaction summary: the summary is a real message, so the rollback has to remove it from the store as well.
    /// - Dependencies: `DatabaseManager.deleteMessage`, `AppLog.reportFailure`.
    @discardableResult
    package func deleteMessage(id: String) -> Bool {
        do {
            try db.deleteMessage(id: id)
            return true
        } catch {
            AppLog.reportFailure("Delete message from chat history", error: error)
            return false
        }
    }

    /// Load messages from the program database.
    /// `offset` counts from the oldest row (ASC). The initial history load uses
    /// `loadMessageTail` — oldest-first + limit hides new messages as soon as a
    /// session outgrows the page size.
    ///
    /// Эта версия загружает «lite»-части: тексты результатов тулов НЕ
    /// читаются из БД (вместо них — метаданные `toolResultMeta`), чтобы
    /// открытие чата не тащило тяжёлые выды. Результаты подгружаются
    /// лениво через чтение точной части; экспорт использует `hydrateExportSnapshot`.
    /// - Input: `sessionId` — String, `limit` — Int?, `offset` — Int
    /// - Output: [Message]
    /// - What: Load messages from the program database. `offset` counts from the oldest row (ASC). The initial history load uses `loadMessageTail` — oldest-first + limit hides new messages as soon as a session outgrows the page size.
    /// - Dependencies: `Message`, `MessageMetadataCodec.decode`, `MessagePartContent`, `ToolResultMeta`, `AppLog.append`, `Failed`
    package func loadMessages(sessionId: String, limit: Int? = nil, offset: Int = 0) -> [Message] {
        loadLiteMessageRows(sessionId: sessionId, limit: limit, offset: offset, takeTail: false)
    }

    /// - Input: сессия и окно; takeTail выбирает ограниченное чтение с конца.
    /// - Output: лайт-строки в порядке отображения.
    /// - What: оба пути применяют одинаковую пакетную проекцию частей.
    /// - Dependencies: DatabaseManager, MessageMetadataCodec.
    private func loadLiteMessageRows(sessionId: String, limit: Int?, offset: Int, takeTail: Bool) -> [Message] {
        do {
            let records: [MessageRecord]
            if takeTail, let limit {
                records = try db.getMessageTail(sessionId: sessionId, take: limit)
            } else {
                records = try db.getMessagesBySession(sessionId: sessionId, limit: limit, offset: offset)
            }
            // Одним пакетом на всё окно, а не запросом на каждое сообщение.
            let partsByMessage = AppLog.attempt("Load message parts of \(sessionId)") {
                try db.getMessagePartsForHistoryDisplay(messageIds: records.map(\.id))
            } ?? [:]
            return records.map { record in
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
                    contextSummary: metadata.contextSummary,
                    toolResultMeta: toolResultMeta
                )
                message.litePartRecordIDs = liteParts.map(\.id)
                if toolResultMeta.values.contains(where: \.hasStoredResult) {
                    message.liteToolResultSnapshotID = UUID()
                }
                return message
            }
        } catch {
           AppLog.append("❌ Failed to load messages: \(error)")
            return []
        }
    }

    /// Полная загрузка сообщений со всеми текстами результатов тулов.
    /// Используется там, где нужен именно полный контент (экспорт,
    /// транскрипт), а не ленивый рендер чата.
    /// - Input: `sessionId` — String, `limit` — Int?, `offset` — Int
    /// - Output: [Message]
    /// - What: Полная загрузка сообщений со всеми текстами результатов тулов. Используется там, где нужен именно полный контент (экспорт, транскрипт), а не ленивый рендер чата.
    /// - Dependencies: `Message`, `MessageMetadataCodec.decode`, `AppLog.append`, `Failed`
    package func loadMessagesFull(sessionId: String, limit: Int? = nil, offset: Int = 0) -> [Message] {
        do {
            let records = try db.getMessagesBySession(sessionId: sessionId, limit: limit, offset: offset)
            return records.map { record in
                let parts = AppLog.attempt("Load parts of message \(record.id)") {
                    try db.getMessageParts(messageId: record.id)
                } ?? []
                let metadata = MessageMetadataCodec.decode(record.metadata)
                return Message(
                    id: record.id,
                    role: stringToRole(record.role),
                    content: record.content,
                    isStreaming: false,
                    parts: parts.map { convertPartRecord($0) },
                    reasoning: record.reasoning ?? "",
                    isFinished: record.isFinished,
                    wasInterrupted: metadata.wasInterrupted,
                    sendInfo: metadata.sendInfo,
                    contextSummary: metadata.contextSummary
                )
            }
        } catch {
           AppLog.append("❌ Failed to load messages: \(error)")
            return []
        }
    }

    /// Гидрация сообщений результатами тулов: сначала из RAM-хранилища
    /// `ToolResultStore`, затем (для недостающих) одним пакетным запросом из БД. Результаты сохраняются в store, чтобы повторные обращения
    /// не лезли в базу.
    ///
    /// Вход: `messages` — lite-загруженные сообщения.
    /// Выход: сообщения с заполненными результатами там, где они есть.
    /// Зависимости: `ToolResultHydrationLogic`, `ToolResultStore`,
    /// `DatabaseManager.getToolResults`.
    @MainActor
    package func hydrateToolResults(_ messages: [Message], store: ToolResultStore) -> [Message] {
        let keys = ToolResultHydrationLogic.keysNeeded(messages: messages)
        guard !keys.isEmpty else { return messages }
        let split = ToolResultHydrationLogic.splitKeys(keys, memory: store.results)
        var available = split.fromMemory
        if !split.missing.isEmpty {
            let fromDB = AppLog.attempt("Load tool results for hydration") {
                try db.getToolResults(callIDs: split.missing)
            } ?? [:]
            available.merge(fromDB) { _, new in new }
            store.insert(fromDB)
        }
        return ToolResultHydrationLogic.apply(results: available, to: messages)
    }

    /// Догрузка тяжёлых частей сообщений (reasoning, аргументы тулов, собранный
    /// контекст, картинки) для слоистой загрузки чата: первая загрузка читает
    /// только текст, остальное приходит при раскрытии спойлера или открытии
    /// деталей.
    ///
    /// - Input: сообщения из feed (части уже lite).
    /// - Output: те же сообщения, у которых тяжёлые части заполнены из БД.
    /// - What: собирает id сообщений с пустой тяжёлой частью и одним пакетным
    ///   запросом достаёт полные части; тексты результатов тулов не трогает.
    /// - Dependencies: `DatabaseManager.getMessagePartsFull`, `convertPartRecord`,
    ///   `AppLog.attempt`.
    package func hydrateMessageParts(_ messages: [Message]) -> [Message] {
        let ids = messages.filter { $0.parts.contains(where: Self.needsHeavyPartHydration) }.map(\.id)
        guard !ids.isEmpty else { return messages }
        let full = AppLog.attempt("Hydrate heavy message parts of \(ids.count) messages") {
            try db.getMessagePartsFull(messageIds: ids)
        } ?? [:]
        return messages.map { message in
            guard let records = full[message.id], !records.isEmpty else { return message }
            var copy = message
            copy.parts = records.map { convertPartRecord($0) }
            return copy
        }
    }

    /// - Input: one visible lite row and the session that still owns it.
    /// - Output: complete parts only for the exact recorded row identities.
    /// - What: checks session ownership inside the query and discards stale or replaced layouts.
    /// - Dependencies: `getMessagePartsFull`, `convertPartRecord`.
    package func loadOwnedHeavyParts(for message: Message, sessionID: String) -> [MessagePartContent]? {
        guard !sessionID.isEmpty, let ids = message.litePartRecordIDs,
              ids.count == message.parts.count,
              message.parts.contains(where: Self.needsHeavyPartHydration) else { return nil }
        let records = AppLog.attempt("Read visible heavy message parts") {
            try db.getMessagePartsFull(messageIds: [message.id], ownedBySession: sessionID)
        }?[message.id]
        guard let records, records.map(\.id) == ids else { return nil }
        return records.map { record in
            let part = convertPartRecord(record)
            // Match the lite reader's stable fallback for old text tool calls.
            if case .toolCall(let name, let args, let result, let callID) = part {
                return .toolCall(name: name, args: args, result: result,
                                 callID: callID?.isEmpty == false ? callID : record.id)
            }
            return part
        }
    }

    /// - Input: the current visible parts and verified stored parts.
    /// - Output: a changed presentation, or nil on mismatch or when already hydrated.
    /// - What: fills only lite placeholders; newer text and loaded tool results stay in memory.
    /// - Dependencies: `needsHeavyPartHydration`.
    package static func fillHeavyPartPlaceholders(current: [MessagePartContent],
                                                  stored: [MessagePartContent]) -> [MessagePartContent]? {
        guard current.count == stored.count else { return nil }
        var next = current
        var changed = false
        for index in current.indices {
            switch (current[index], stored[index]) {
            case (.text(_), .text(_)), (.reasoning(_), .reasoning(_)),
                 (.compiledContext(_), .compiledContext(_)), (.image(_, _), .image(_, _)),
                 (.routeInfo(_), .routeInfo(_)), (.orchestratorNote(_), .orchestratorNote(_)),
                 (.stepStart, .stepStart), (.stepFinish, .stepFinish), (.contextAssembly(_), .contextAssembly(_)):
                if needsHeavyPartHydration(current[index]), !needsHeavyPartHydration(stored[index]) {
                    next[index] = stored[index]
                    changed = true
                }
            case let (.toolCall(name, args, result, id), .toolCall(storedName, storedArgs, _, storedID)):
                guard name == storedName, id == storedID else { return nil }
                if args == "{}", storedArgs != "{}" {
                    next[index] = .toolCall(name: name, args: storedArgs, result: result, callID: id)
                    changed = true
                }
            default:
                return nil
            }
        }
        return changed ? next : nil
    }

    /// - Input: one display part.
    /// - Output: true if the lite history reader may have left a placeholder.
    /// - What: keeps the heavy-parts request lazy for both exporting and the visible chat.
    /// - Dependencies: `MessagePartContent`.
    static func needsHeavyPartHydration(_ part: MessagePartContent) -> Bool {
        switch part {
        case .reasoning(let text), .compiledContext(let text), .text(let text),
             .orchestratorNote(let text): return text.isEmpty
        case .toolCall(_, let args, _, _): return args == "{}"
        case .image(let base64, _): return base64.isEmpty
        case .routeInfo(let chips): return chips.isEmpty
        default: return false
        }
    }

    /// Total persisted messages of a session.
    /// - Input: `sessionId` — String
    /// - Output: Int
    /// - What: Total persisted messages of a session.
    /// - Dependencies: нет
    package func messageCount(sessionId: String) -> Int {
        AppLog.attempt("Count messages of \(sessionId)") { try db.countMessages(sessionId: sessionId) } ?? 0
    }

    /// User messages with visible text in the whole session — the unit the
    /// chat navigator numbers, independent of the loaded history page.
    /// - Input: `sessionId` — String
    /// - Output: Int
    /// - What: User messages with visible text in the whole session — the unit the chat navigator numbers, independent of the loaded history page.
    /// - Dependencies: нет
    package func userMessageCount(sessionId: String) -> Int {
        AppLog.attempt("Count user messages of \(sessionId)") {
            try db.countUserMessages(sessionId: sessionId)
        } ?? 0
    }

    /// Newest `take` messages in ASC display order (`nil` = all). The initial
    /// history load MUST use the tail: oldest-first + limit hides every new
    /// message once a session grows past the page size, and nothing can page
    /// to them afterwards.
    /// - Input: `sessionId` — String, `take` — Int?
    /// - Output: [Message]
    /// - What: Newest `take` messages in ASC display order (`nil` = all). The initial history load MUST use the tail: oldest-first + limit hides every new message once a session grows past the page size, and nothing can page to them afterwards.
    /// - Dependencies: `Message`
    package func loadMessageTail(sessionId: String, take: Int?) -> [Message] {
        guard let take else { return loadMessages(sessionId: sessionId, limit: nil) }
        guard take > 0 else { return [] }
        return loadLiteMessageRows(sessionId: sessionId, limit: take, offset: 0, takeTail: true)
    }

    /// Полный хвост истории (со всеми результатами тулов) — для экспорта
    /// и транскриптов, где нужен весь контент.
    /// - Input: `sessionId` — String, `take` — Int?
    /// - Output: [Message]
    /// - What: Полный хвост истории (со всеми результатами тулов) — для экспорта и транскриптов, где нужен весь контент.
    /// - Dependencies: `Message`
    package func loadMessageTailFull(sessionId: String, take: Int?) -> [Message] {
        guard let take else { return loadMessagesFull(sessionId: sessionId, limit: nil) }
        let total = messageCount(sessionId: sessionId)
        let bounded = min(max(take, 0), total)
        guard bounded > 0 else { return [] }
        return loadMessagesFull(sessionId: sessionId, limit: bounded, offset: total - bounded)
    }

    /// One older page preceding the currently displayed tail. `loadedCount` is
    /// how many messages are already shown. Returns the page (ASC) plus whether
    /// even older rows remain.
    /// - Input: `sessionId` — String, `loadedCount` — Int, `pageSize` — Int
    /// - Output: (messages: [Message], hasMore: Bool)
    /// - What: One older page preceding the currently displayed tail. `loadedCount` is how many messages are already shown. Returns the page (ASC) plus whether even older rows remain.
    /// - Dependencies: `Message`
    package func loadOlderPage(sessionId: String, loadedCount: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) {
        let total = messageCount(sessionId: sessionId)
        let olderCount = total - max(loadedCount, 0)
        guard olderCount > 0, pageSize > 0 else { return ([], false) }
        let take = min(pageSize, olderCount)
        let offset = olderCount - take
        let page = loadMessages(sessionId: sessionId, limit: take, offset: offset)
        return (page, offset > 0)
    }
    
    /// Shared conversion for every part-record shape (global + per-project
    /// DBs use identical column sets). Audit ARCH-09: the two previous
    /// converters were byte-identical — one canonical implementation now
    /// serves both call sites.
    /// - Input: `type` — String, `content` — String?, `toolName` — String?, `toolArgs` — String?, `toolResult` — String?, `toolCallId` — String?
    /// - Output: MessagePartContent
    /// - What: Shared conversion for every part-record shape (global + per-project DBs use identical column sets). Audit ARCH-09: the two previous converters were byte-identical — one canonical implementation now serves both call sites.
    /// - Dependencies: `MessagePartContent`, `JSONSerialization.jsonObject`, `JSONDecoder`, `ContextAssemblyReport.self`
    private func convertPartFields(type: String,
                                   content: String?,
                                   toolName: String?,
                                   toolArgs: String?,
                                   toolResult: String?,
                                   toolCallId: String?) -> MessagePartContent {
        switch type {
        case "text":
            return .text(content ?? "")
        case "reasoning":
            return .reasoning(content ?? "")
        case "tool_call":
            return .toolCall(
                name: toolName ?? "",
                args: toolArgs ?? "{}",
                result: toolResult,
                callID: toolCallId
            )
        case "step_start":
            return .stepStart
        case "step_finish":
            return .stepFinish
        case "image":
            if let content {
                let parts = content.split(separator: "|", maxSplits: 1)
                let mimeType = parts.count > 0 ? String(parts[0]) : "image/png"
                let base64 = parts.count > 1 ? String(parts[1]) : ""
                return .image(base64: base64, mimeType: mimeType)
            }
            // Тяжёлая картинка не читалась: часть остаётся картинкой-пустышкой,
            // чтобы догрузка знала, что именно вернуть.
            return .image(base64: "", mimeType: "image/png")
        case "route_info":
            if let content,
               let data = content.data(using: .utf8),
               let chips = AppLog.attempt("Decode route chips",
                                          { try JSONSerialization.jsonObject(with: data) }) as? [String] {
                return .routeInfo(chips: chips)
            }
            return .routeInfo(chips: [])
        case "compiled_context":
            return .compiledContext(content ?? "")
        case "orchestrator_note":
            return .orchestratorNote(content ?? "")
        case "context_assembly":
            if let content,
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
    
    /// Конвертировать MessagePartRecord (общая БД) в MessagePartContent
    /// - Input: `record` — MessagePartRecord
    /// - Output: MessagePartContent
    /// - What: Конвертировать MessagePartRecord (общая БД) в MessagePartContent
    /// - Dependencies: `MessagePartRecord`, `MessagePartContent`
    func convertPartRecord(_ record: MessagePartRecord) -> MessagePartContent {
        convertPartFields(type: record.type,
                          content: record.content,
                          toolName: record.toolName,
                          toolArgs: record.toolArgs,
                          toolResult: record.toolResult,
                          toolCallId: record.toolCallId)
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

    /// Конвертировать ProjectMessagePartRecord (per-project БД) в MessagePartContent
    /// - Input: `record` — ProjectMessagePartRecord
    /// - Output: MessagePartContent
    /// - What: Конвертировать ProjectMessagePartRecord (per-project БД) в MessagePartContent
    /// - Dependencies: `ProjectMessagePartRecord`, `MessagePartContent`
    private func convertProjectPartRecord(_ record: ProjectMessagePartRecord) -> MessagePartContent {
        convertPartFields(type: record.type,
                          content: record.content,
                          toolName: record.toolName,
                          toolArgs: record.toolArgs,
                          toolResult: record.toolResult,
                          toolCallId: record.toolCallId)
    }
    
}
