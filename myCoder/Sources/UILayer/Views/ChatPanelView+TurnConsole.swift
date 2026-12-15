import Foundation

/// Консоль хода прямого OpenAI-совместимого провайдера (owner 2026-12-15):
/// каждое действие цикла — одной строкой без тел запросов/ответов, — плюс
/// защита от исполнения ответа, оборванного лимитом вывода провайдера.
extension ChatPanelView {

    /// - Input: номер итерации, модель, сообщения запроса, параметры, id чата.
    /// - Output: none.
    /// - What: «→ request #N model msgs=K ctx=X KB max_tokens=…» в консоль.
    /// - Dependencies: `ChatConsoleLog`, `ModelCallParametersStore`.
    package nonisolated static func logTurnRequest(iteration: Int, model: String,
                                                   messages: [DirectChatMessage], sessionID: String?) async {
        let bytes = messages.reduce(0) { $0 + $1.content.utf8.count }
        let maxTokens = ModelCallParametersStore.parameters(for: model).maxTokens.map(String.init) ?? "provider default"
        await ChatConsoleLog.record(sessionID,
            "→ request #\(iteration + 1) \(model) msgs=\(messages.count) ctx=\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) max_tokens=\(maxTokens)")
    }

    /// - Input: ответ модели, номер итерации, момент начала запроса, id чата.
    /// - Output: none.
    /// - What: «← reply #N 12.3 s chars=… finish=… tokens in/out» в консоль.
    /// - Dependencies: `ChatConsoleLog`.
    package nonisolated static func logTurnResponse(_ result: DirectChatResult, iteration: Int,
                                                    startedAt: Date, sessionID: String?) async {
        let seconds = String(format: "%.1f", Date().timeIntervalSince(startedAt))
        let tokens = result.usage.map { " tokens in=\($0.promptTokens) out=\($0.completionTokens)" } ?? ""
        let reasoning = result.reasoning.map { " reasoning=\($0.count)" } ?? ""
        await ChatConsoleLog.record(sessionID,
            "← reply #\(iteration + 1) \(seconds) s chars=\(result.content.count)\(reasoning) finish=\(result.finishReason ?? "—")\(tokens)")
    }

    /// - Input: вызовы, разобранные из ответа, и id чата.
    /// - Output: none.
    /// - What: по строке на вызов: имя и путь/команда (без содержимого файлов).
    /// - Dependencies: `ChatConsoleLog`.
    package nonisolated static func logParsedCalls(_ calls: [WebToolCall], sessionID: String?) async {
        for call in calls {
            let target = ["path", "command", "pattern", "url", "query", "id"]
                .compactMap { key in call.arguments[key].map { "\(key)=\($0)" } }
                .first ?? ""
            let content = call.arguments["content"].map { " content=\($0.count) chars" } ?? ""
            await ChatConsoleLog.record(sessionID, "⚙︎ call \(call.name) \(target)\(content)")
        }
    }

    /// - Input: вызов, его результат, id чата.
    /// - Output: none.
    /// - What: StreamDiagnostics (если включён) и строка консоли с началом результата.
    /// - Dependencies: `StreamDiagnostics`, `ChatConsoleLog`.
    package nonisolated static func logToolResult(_ call: WebToolCall, result: String, sessionID: String?) async {
        if StreamDiagnostics.isEnabled {
            StreamDiagnostics.log("[TOOL] \(call.name) result_bytes=\(result.utf8.count)", file: "/tmp/mycoder_agent.log")
        }
        let head = String(result.prefix(160))
        await ChatConsoleLog.record(sessionID, "✓ \(call.name) → \(result.utf8.count) B: \(head)")
    }

    /// Ответ оборван лимитом вывода и содержит вызов инструмента.
    ///
    /// - Input: ответ, переписка и таймлайн хода (дополняются), id ответа и чата.
    /// - Output: true — вызовы НЕ исполнены, модели ушло объяснение; цикл
    ///   должен перейти к следующей итерации.
    /// - What: строка в чат и консоль, assistant-ответ + подсказка модели в переписку.
    /// - Dependencies: `TruncatedResponseLogic`, `publishTimeline`, `ChatConsoleLog`.
    package func handleCutByOutputLimit(_ result: DirectChatResult,
                                        conversation: inout [DirectChatMessage],
                                        timelineParts: inout [MessagePartContent],
                                        assistantID: String,
                                        sessionID: String?) async -> Bool {
        guard TruncatedResponseLogic.mustSuppressToolCalls(
            finishReason: result.finishReason, response: result.content) else { return false }
        let tokens = result.usage?.completionTokens
        let note = TruncatedResponseLogic.userNote(completionTokens: tokens)
        timelineParts.append(.orchestratorNote(note))
        publishTimeline(timelineParts, assistantID: assistantID)
        await ChatConsoleLog.record(sessionID, "✂︎ " + note)
        conversation.append(DirectChatMessage(role: "assistant", content: result.content))
        conversation.append(DirectChatMessage(
            role: "user",
            content: TruncatedResponseLogic.modelFeedback(completionTokens: tokens, contentChars: result.content.count)))
        return true
    }
}
