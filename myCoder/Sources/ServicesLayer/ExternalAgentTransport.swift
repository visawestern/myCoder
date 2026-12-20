import Foundation
import MyCoderCore

/// Ответ внешнего агента за один ход: агент сам исполняет свои инструменты
/// (ACP, `opencode serve`), поэтому приложению приходит только итог.
package struct ExternalAgentReply: Sendable, Equatable {
    package let text: String
    package let reasoning: String?
    package let usage: UsageCapture?

    /// - Input: текст ответа, reasoning и учёт токенов агента.
    /// - Output: ответ.
    /// - What: хранит итог хода внешнего агента.
    /// - Dependencies: нет.
    package init(text: String, reasoning: String? = nil, usage: UsageCapture? = nil) {
        self.text = text
        self.reasoning = reasoning
        self.usage = usage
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
    /// - Output: поток: текст ответа, учёт токенов, конец ответа `stop`.
    /// - What: выполняет запрос к агенту и переводит итог в события движка.
    /// - Dependencies: `fetch`.
    package func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        try Task.checkCancellation()
        let reply = try await fetch()
        try Task.checkCancellation()
        return AsyncThrowingStream { continuation in
            continuation.yield(.text(reply.text))
            if let usage = reply.usage { continuation.yield(.usage(usage)) }
            continuation.yield(.finish(reason: "stop"))
            continuation.finish()
        }
    }

    /// Шагов у хода внешнего агента ровно один: продолжения, подсказки и
    /// ремонт вызовов приложения к нему не применяются.
    package static let maxIterations = 1
}
