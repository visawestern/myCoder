import Foundation
import MyCoderCore

/// Ответ внешнего агента за один ход: агент сам исполняет свои инструменты
/// (ACP, `opencode serve`), поэтому приложению приходит только итог.
package struct ExternalAgentReply: Sendable, Equatable {
    package let text: String
    package let reasoning: String?
    package let usage: UsageCapture?
    package let wasCutByOutputLimit: Bool

    /// - Input: текст, reasoning, учёт токенов и причина завершения ответа агента.
    /// - Output: ответ.
    /// - What: хранит итог хода и нормализует признак обрыва по лимиту вывода.
    /// - Dependencies: StreamContinuationLogic.
    package init(text: String, reasoning: String? = nil, usage: UsageCapture? = nil, finishReason: String? = nil) {
        self.text = text
        self.reasoning = reasoning
        self.usage = usage
        self.wasCutByOutputLimit = StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason)
    }
}

/// Транспорт хода для внешнего агента (книга, п. 2.2): один запрос с
/// повторами внутри клиента, инструменты агент исполняет у себя.
///
/// Транспорт не разбирает вызовы из текста: блок вызова в ответе агента —
/// его собственный протокол, и исполнять его локально нельзя. Reasoning
/// уходит вызывающему вместе с ответом, а не порциями: агент отдаёт его
/// целиком, и показ не должен его удваивать.
package final class ExternalAgentTransport: ChatTransport {
    private let fetch: () async throws -> ExternalAgentReply

    /// - Input: запрос к агенту (с повторами клиента).
    /// - Output: транспорт.
    /// - What: хранит запрос до шага движка.
    /// - Dependencies: нет.
    package init(fetch: @escaping () async throws -> ExternalAgentReply) {
        self.fetch = fetch
    }

    /// - Input: запрос шага движка (история не нужна: её держит агент).
    /// - Output: текст, учёт токенов, уведомление об обрыве (если есть) и нормализованное завершение.
    /// - What: выполняет запрос к агенту и переводит итог в события движка.
    /// - Dependencies: `fetch`.
    package func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        try Task.checkCancellation()
        let reply = try await fetch()
        try Task.checkCancellation()
        return AsyncThrowingStream { continuation in
            continuation.yield(.text(reply.text))
            if let usage = reply.usage { continuation.yield(.usage(usage)) }
            if reply.wasCutByOutputLimit { continuation.yield(.notice("ACP: " + L.t("cut by the output limit"))) }
            continuation.yield(.finish(reason: reply.wasCutByOutputLimit ? "length" : "stop"))
            continuation.finish()
        }
    }

    /// Шагов у хода внешнего агента ровно один: продолжения, подсказки и
    /// ремонт вызовов приложения к нему не применяются.
    package static let maxIterations = 1
}
