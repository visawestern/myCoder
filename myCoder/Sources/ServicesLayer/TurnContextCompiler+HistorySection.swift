import Foundation

import MyCoderCore
import MyCoderStorage
extension TurnContextCompiler {

    // MARK: - Chat history

    /// Compact transcript of the prior chat turns. The chat itself is context
    /// (user directive 2026-10-30): later prompts use the studied data AND
    /// the history; project-less chats use the history as their only context.
    ///
    /// Директива 2026-11-14: последние вопросы и ответы дополнительно
    /// сохраняются дословно, чтобы модель их не забывала.
    ///
    /// Вход: ходы чата, лимиты ходов/символов.
    /// Выход: секция «История чата»; сводка сжатия в её начале — целиком.
    /// Зависимости: `HistoryCompactifier`.
    package static func historySection(_ turns: [ChatHistoryBuilder.Turn],
                               maxTurns: Int = 40,
                               maxCharsPerTurn: Int = 800,
                               language: AppLanguage = .russian) -> ContextSection {
        var cleaned = turns.filter { $0.evidence == .dialogue && ($0.role == "user" || $0.role == "assistant") }
        // C1 (ревью 2026-12-13): сводка сжатия — единственная копия ранней
        // части разговора. Она идёт в секцию целиком, а не через выжимку
        // тезисов и не под обрезку `maxTurns`.
        var summaryText = ""
        if let head = cleaned.first,
           head.content.hasPrefix(ConversationCompactionLogic.summaryMarker) {
            summaryText = String(head.content.dropFirst(ConversationCompactionLogic.summaryMarker.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            cleaned.removeFirst()
        }
        let recent = cleaned.count > maxTurns ? Array(cleaned.suffix(maxTurns)) : cleaned
        // User directive 2026-11-08: history enters the pack as a compact
        // thesis chain (done / not-done per the chat's version), not as a raw
        // dump of full messages. Each extracted thesis is short, so we keep
        // many more turns than the old raw 12.
        var body = HistoryCompactifier.compact(recent, language: language)
        // Директива 2026-11-14: последние вопросы и ответы сохраняются
        // дословно, чтобы модель их не забывала.
        let recentText = HistoryCompactifier.recentExchanges(recent, language: language)
        if !recentText.isEmpty {
            body += (language == .russian ? "\n\nПоследние вопросы и ответы (дословно):\n" : "\n\nRecent exchanges (verbatim):\n") + recentText
        }
        if !summaryText.isEmpty {
            body = (language == .russian ? "Сводка ранней части разговора:\n" : "Earlier conversation summary:\n") + summaryText
                + (body.isEmpty ? "" : "\n\n" + body)
        }
        return ContextSection(title: "История чата", body: body)
    }

    /// Context pack built ONLY from the chat history — for chats without a
    /// project, where previous messages are the only context that exists.
    /// Like `compile`, the user's current message is always included first
    /// (the request is never shortened or hidden).
    ///
    /// Вход: сообщение пользователя, ходы чата, бюджет, лимиты, система.
    /// Выход: собранный пакет или nil.
    /// Зависимости: `historySection`, `render`.
    /// - Input: `message` — String, `turns` — [ChatHistoryBuilder.Turn], `budgetTokens` — Int, `maxTurns` — Int, `systemPrompt` — String?
    /// - Output: CompiledContextPack?
    /// - What: Context pack built ONLY from the chat history — for chats without a project, where previous messages are the only context that exists. Like `compile`, the user's current message is always included first (the request is never shortened or hidden).
    /// - Dependencies: `ChatHistoryBuilder`, `Turn`, `CompiledContextPack`, `ContextSection`, `ContextManifest`
    package static func compileChatHistory(message: String,
                                   turns: [ChatHistoryBuilder.Turn],
                                   budgetTokens: Int = defaultBudgetTokens,
                                   maxTurns: Int = 40,
                                   systemPrompt: String? = nil, language: AppLanguage = .russian) -> CompiledContextPack? {
        let request = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let history = historySection(turns, maxTurns: maxTurns, language: language)
        guard !request.isEmpty || !history.body.isEmpty else { return nil }
        var sections = [ContextSection(title: "Запрос", body: request)]
        if !history.body.isEmpty {
            sections.append(history)
        }
        let text = render(sections: sections, unknowns: [], dropped: [], language: language)
        return CompiledContextPack(
            sections: sections,
            citations: [],
            unknowns: [],
            manifest: ContextManifest(included: [], dropped: [], considered: 0),
            estimatedTokens: (text.utf8.count + bytesPerToken - 1) / bytesPerToken,
            text: text,
            memoryIDs: [],
            ledgerSummary: nil,
            planStatus: nil,
            systemPrompt: systemPrompt, language: language
        )
    }
}
