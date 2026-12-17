import Foundation

/// Длительность субагента в списке (владелец 17.12): у работающего она тикает
/// каждую секунду от старта, у завершённого фиксируется по последнему событию,
/// а не «зависает» до следующего обновления списка.
package enum SubagentDurationLogic {
    /// - Input: время создания сессии, последнего события, идёт ли работа,
    ///   «сейчас».
    /// - Output: короткая подпись (12s, 3m, 2h).
    /// - What: работающий считается от создания до «сейчас»; завершённый —
    ///   от создания до последнего события (updatedAt), не меньше нуля.
    /// - Dependencies: `ChatSession.durationLabel(since:now:)`.
    package static func label(createdAt: Date,
                              updatedAt: Date,
                              isRunning: Bool,
                              now: Date = Date()) -> String {
        if isRunning {
            return ChatSession.durationLabel(since: createdAt, now: max(now, createdAt))
        }
        return ChatSession.durationLabel(since: createdAt, now: max(updatedAt, createdAt))
    }
}
