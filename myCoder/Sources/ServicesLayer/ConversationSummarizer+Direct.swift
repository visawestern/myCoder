import Foundation

import MyCoderCore

extension ConversationSummarizer {
    /// - Input: адрес, ключ и модель OpenAI-совместимого провайдера, гейт
    ///   квот приложения; тестовые настройки и конфигурация транспорта — опционально.
    /// - Output: транспорт сводки истории.
    /// - What: простой однократный запрос без стрима и протокола инструментов;
    ///   видимый чат он не трогает. Запрос живёт в Services, а не во вью
    ///   (книга, п. 3.1).
    /// - Dependencies: `DirectChatClient.send`, `URLSessionDirectChatTransport`,
    ///   `ConversationCompactionLogic.summaryRequestTimeout`.
    package static func openAICompatibleTransport(
        baseURL: String, apiKey: String?, model: String, providerID: String? = nil, quotaGate: QuotaGate?,
        quotaDefaults: UserDefaults = .standard,
        prepareTransport: @escaping (URLSessionDirectChatTransport) -> URLSessionDirectChatTransport = { $0 }
    ) -> Transport {
        { prompt in
            let transport = prepareTransport(
                URLSessionDirectChatTransport(timeout: ConversationCompactionLogic.summaryRequestTimeout)
            )
            let result = try await DirectChatClient.send(
                baseURL: baseURL, apiKey: apiKey, providerID: providerID, model: model,
                messages: [DirectChatMessage(role: "user", content: prompt)],
                transport: transport, quotaGate: quotaGate, quotaDefaults: quotaDefaults)
            return result.content
        }
    }
}
