import Foundation

import MyCoderCore
/// Запрос одного шага хода для транспорта (книга, п. 3.1).
///
/// Input: сообщения диалога, модель, параметры вызова и нативные схемы
/// инструментов. Output: неизменяемое описание запроса для любого транспорта.
/// Dependencies: `DirectChatMessage`, `ModelCallParameters`.
package struct TurnRequest {
    package var messages: [DirectChatMessage]
    package var model: String
    package var parameters: ModelCallParameters
    package var tools: [[String: Any]]?

    package init(messages: [DirectChatMessage],
                 model: String,
                 parameters: ModelCallParameters = ModelCallParameters(),
                 tools: [[String: Any]]? = nil) {
        self.messages = messages
        self.model = model
        self.parameters = parameters
        self.tools = tools
    }
}

/// Событие транспорта модели (книга, п. 3.1): единый формат для прямого
/// OpenAI-совместимого пути, ACP, web и остальных адаптеров.
package enum TransportEvent: Equatable, Sendable {
    /// Накопленный видимый текст итерации.
    case text(String)
    /// Порция reasoning.
    case reasoning(String)
    /// Нативный вызов инструмента (после склейки аргументов).
    case toolCall(NativeToolCall)
    /// Учёт токенов.
    case usage(UsageCapture)
    /// Конец ответа: причина провайдера (`stop`, `length`, `tool_calls`…).
    case finish(reason: String?)
}

/// Транспорт модели (книга, п. 3.1): тонкий адаптер над конкретным протоколом.
/// Движок хода не знает, прямой это OpenAI-совместимый путь, ACP или web.
package protocol ChatTransport {
    /// - Input: запрос шага.
    /// - Output: поток событий транспорта; ошибка закрывает поток.
    /// - What: единственная точка связи с провайдером.
    /// - Dependencies: `TurnRequest`, `TransportEvent`.
    func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error>
}
