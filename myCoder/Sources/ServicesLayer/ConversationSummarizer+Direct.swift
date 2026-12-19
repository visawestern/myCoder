import Foundation

import MyCoderCore

extension ConversationSummarizer {
    /// - Input: адрес, ключ и модель OpenAI-совместимого провайдера.
    /// - Output: транспорт сводки истории.
    /// - What: простой однократный запрос без стрима и протокола инструментов;
    ///   видимый чат он не трогает. Запрос живёт в Services, а не во вью
    ///   (книга, п. 3.1).
    /// - Dependencies: `DirectChatClient.send`, `URLSessionDirectChatTransport`,
    ///   `ConversationCompactionLogic.summaryRequestTimeout`.
    package static func openAICompatibleTransport(baseURL: String, apiKey: String?, model: String) -> Transport {
        { prompt in
            let result = try await DirectChatClient.send(
                baseURL: baseURL, apiKey: apiKey, model: model,
                messages: [DirectChatMessage(role: "user", content: prompt)],
                transport: URLSessionDirectChatTransport(timeout: ConversationCompactionLogic.summaryRequestTimeout))
            return result.content
        }
    }
}
