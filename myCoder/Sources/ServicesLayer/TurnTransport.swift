import Foundation

import MyCoderCore
/// Как оформлять результаты вызовов в истории: нативный протокол
/// (`assistant.tool_calls` + `role: tool`) или текстовый
/// (```tool_result``` в user-сообщении).
package enum TurnToolMessageStyle: Sendable {
    case native
    case text
}

/// Запрос одного шага хода для транспорта (книга, п. 3.1).
///
/// Input: сообщения диалога, модель, параметры вызова и нативные схемы
/// инструментов. Output: неизменяемое описание запроса для любого транспорта.
/// Dependencies: `DirectChatMessage`, `ModelCallParameters`, `ToolSchema`.
package enum OrdinaryPhysicalIteration: Equatable, Sendable {
    case normal
    /// A host-originated bounded tail after an actually confirmed output limit.
    /// This tag adds no authority: it denies context trimming/rotation/replay.
    case confirmedOutputContinuation
}

package struct TurnRequest {
    package var messages: [DirectChatMessage]
    package var model: String
    package var parameters: ModelCallParameters
    package var tools: [ToolSchema]?
    /// Как вернуть результаты вызовов модели (нативный протокол или текст).
    package var toolMessageStyle: TurnToolMessageStyle
    package var ordinaryIteration: OrdinaryPhysicalIteration

    package init(messages: [DirectChatMessage],
                 model: String,
                 parameters: ModelCallParameters = ModelCallParameters(),
                 tools: [ToolSchema]? = nil,
                 toolMessageStyle: TurnToolMessageStyle = .native,
                 ordinaryIteration: OrdinaryPhysicalIteration = .normal) {
        self.messages = messages
        self.model = model
        self.parameters = parameters
        self.tools = tools
        self.toolMessageStyle = toolMessageStyle
        self.ordinaryIteration = ordinaryIteration
    }
}

/// Событие транспорта модели (книга, п. 3.1): единый формат для прямого
/// OpenAI-совместимого пути, ACP, web и остальных адаптеров.
package enum TransportEvent: Equatable, Sendable {
    case requestStarted
    /// Сервер отклонил схемы. С этого шага результаты тоже передаются текстом.
    case textToolFallback
    case retryWaiting(attempt: Int?, until: Date)
    /// Накопленный видимый текст итерации.
    case text(String)
    /// Временное представление аргументов. Событие не запускает инструмент.
    case toolProgress([StreamingToolCard])
    /// Порция reasoning.
    case reasoning(String)
    /// Нативный вызов инструмента (после склейки аргументов).
    case toolCall(NativeToolCall)
    /// Учёт токенов.
    case usage(UsageCapture)
    /// Конец ответа: причина провайдера (`stop`, `length`, `tool_calls`…).
    case finish(reason: String?)
    /// Confirmed origin for repair statistics only; never used to route a request.
    case repairResponseOrigin(ToolCallRepairSource)
    /// Служебная строка (повтор, смена модели, обрыв) для чата.
    case notice(String)
    /// Строка только в консоль (диагностика стрима), без заметки в сообщении.
    case console(String)
    /// Два последовательных обрыва в рамках одного собираемого ответа.
    case outputLimitWarning
    /// Сырые ответы провайдера (кнопка «Сырой ответ»).
    case rawEvents([String])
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
