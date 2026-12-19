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
        case .requestStarted:
            machine.move(to: .requesting)
        case .retryWaiting(let attempt, let until):
            machine.move(to: .retrying(attempt: attempt, at: until))
        case .text, .reasoning:
            machine.noteByte(at: now)
        case .toolStarted(let tool, _, _):
            _ = machine.move(to: .executingTool(tool: tool))
        case .finished:
            _ = machine.move(to: .finished)
        case .toolFinished:
            // Инструмент отработал: дальше снова запрос к модели, а не
            // «running tool…» на всё время запроса.
            _ = machine.move(to: .requesting)
        case .toolProgress(let cards) where !cards.isEmpty:
            machine.noteByte(at: now)
        case .toolProgress, .notice, .console, .rawEvents, .usage,
             .externalSourceRead, .outputLimitWarning:
            break
        }
    }
}
