import Foundation

import MyCoderCore

/// Соответствие событий движка фазам хода (книга, п. 4.3): единственное место,
/// где событие превращается в переход машины.
package enum DirectTurnPhaseLogic {

    /// - Input: машина, событие движка, «сейчас».
    /// - Output: нет (машина обновлена, недопустимый переход отброшен).
    /// - What: текст и рассуждение отмечают байт, старт инструмента проходит
    ///   через ожидание одобрения к исполнению, финал закрывает ход.
    /// - Dependencies: `TurnPhaseMachine`.
    package static func apply(_ machine: inout TurnPhaseMachine,
                              event: TurnEvent,
                              now: Date = Date()) {
        switch event {
        case .text, .reasoning, .toolProgress:
            machine.noteByte(at: now)
        case .toolStarted(let tool, _, _):
            _ = machine.move(to: .awaitingApproval(tool: tool))
            _ = machine.move(to: .executingTool(tool: tool))
        case .finished:
            _ = machine.move(to: .finished)
        case .toolFinished:
            // Инструмент отработал: дальше снова запрос к модели, а не
            // «running tool…» на всё время запроса.
            _ = machine.move(to: .requesting)
        case .notice, .console, .rawEvents, .usage,
             .externalSourceRead, .outputLimitWarning:
            break
        }
    }
}
