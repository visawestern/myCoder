import Foundation
import MyCoderCore
import Synchronization

/// Транспорт хода для провайдера, который сам держит историю сессии и
/// отвечает простым текстом (MiMo Serve и подобные) — книга, п. 2.2.
///
/// Первый ответ уже получен отправкой сообщения пользователя (с файлами и
/// частями), поэтому первый шаг движка отдаёт его без нового запроса.
/// Следующие шаги отправляют серверу только последнее сообщение движка —
/// блок результатов инструментов: остальную историю сервер помнит сам.
/// Вызовы разбираются из текста тем же правилом, что и у других транспортов.
package final class SessionLoopTransport: ChatTransport {
    private let pendingFirst: Mutex<String?>
    private let send: (String) async throws -> String

    /// - Input: первый ответ сервера и отправка следующего сообщения сессии.
    /// - Output: транспорт.
    /// - What: хранит первый ответ до первого шага движка.
    /// - Dependencies: нет.
    package init(firstResponse: String, send: @escaping (String) async throws -> String) {
        self.pendingFirst = Mutex(firstResponse)
        self.send = send
    }

    /// - Input: запрос шага движка.
    /// - Output: поток: текст ответа, вызовы из текста, конец ответа.
    /// - What: первый шаг — сохранённый ответ; дальше — отправка последнего
    ///   сообщения пользователя (результаты инструментов) в сессию сервера.
    ///   Сервер отдаёт полный ответ, поэтому причина конца — `stop`.
    /// - Dependencies: `TransportToolCalls.resolve`.
    package func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        try Task.checkCancellation()
        let text: String
        if let first = pendingFirst.withLock({ value -> String? in
            defer { value = nil }
            return value
        }) {
            text = first
        } else {
            let message = request.messages.last(where: { $0.role == "user" })?.content ?? ""
            text = try await send(message)
        }
        try Task.checkCancellation()
        let calls = TransportToolCalls.resolve(native: [], content: text, finishReason: "stop")
        return AsyncThrowingStream { continuation in
            continuation.yield(.text(text))
            for call in calls { continuation.yield(.toolCall(call)) }
            continuation.yield(.finish(reason: "stop"))
            continuation.finish()
        }
    }
}
