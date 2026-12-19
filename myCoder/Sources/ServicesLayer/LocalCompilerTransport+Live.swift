import Foundation

import MyCoderCore
import MyCoderStorage
/// Live transport: an OpenAI-compatible local server (STRATA) reached
/// with the same client the chat path uses — no streaming, no tools, one turn.
package struct LiveLocalCompilerTransport: LocalCompilerTransporting {
    package let timeout: TimeInterval
    /// Гейт квот приложения (книга, п. 3.4); nil — без учёта квот.
    package let quotaGate: QuotaGate?

    package init(quotaGate: QuotaGate?, timeout: TimeInterval = ChatNetworkTimeouts.noTimeout) {
        self.quotaGate = quotaGate
        self.timeout = timeout
    }

    /// - Input: `candidate` — локальная модель; `prompt`; `system` — системная инструкция.
    /// - Output: текст ответа модели.
    /// - What: собирает messages и отправляет их через `DirectChatClient` с таймаутом.
    /// - Dependencies: `DirectChatClient`, `URLSessionDirectChatTransport`, `DirectChatMessage`.
    package func complete(candidate: LocalModelCandidate, prompt: String, system: String?) async throws -> String {
        var messages: [DirectChatMessage] = []
        if let system, !system.isEmpty {
            messages.append(DirectChatMessage(role: "system", content: system))
        }
        messages.append(DirectChatMessage(role: "user", content: prompt))
        let result = try await DirectChatClient.send(
            baseURL: candidate.baseURL,
            apiKey: candidate.apiKey,
            providerID: candidate.providerID,
            model: candidate.model,
            messages: messages,
            transport: URLSessionDirectChatTransport(timeout: timeout),
            quotaGate: quotaGate
        )
        return result.content
    }
}

