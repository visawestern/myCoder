import Foundation

/// Консоль хода прямого OpenAI-совместимого провайдера (owner 2026-12-15):
/// каждое действие цикла — одной строкой без тел запросов/ответов, — плюс
/// защита от исполнения ответа, оборванного лимитом вывода провайдера.
extension ChatPanelView {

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
        await appState.environment.console.record(sessionID, "✂︎ " + note)
        conversation.append(DirectChatMessage(role: "assistant", content: result.content))
        conversation.append(DirectChatMessage(
            role: "user",
            content: TruncatedResponseLogic.modelFeedback(completionTokens: tokens, contentChars: result.content.count)))
        return true
    }
}
