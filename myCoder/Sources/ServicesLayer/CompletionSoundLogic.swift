import AppKit
import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Контекст окончания хода для решения о звуке.
package struct CompletionTurnContext: Equatable {
    /// Ход реально завершился ответом (не в процессе перегенерации).
    package var completed: Bool
    /// Есть активная цель — работа продолжается, звук не нужен.
    package var activeGoalRunning: Bool
    /// Ход закончился ошибкой.
    package var endedWithError: Bool
    /// Ход остановлен пользователем.
    package var stoppedByUser: Bool
    /// Модель ждёт ответа пользователя (вопрос/разрешение).
    package var awaitingUserInput: Bool

    package init(completed: Bool, activeGoalRunning: Bool, endedWithError: Bool, stoppedByUser: Bool, awaitingUserInput: Bool) {
        self.completed = completed
        self.activeGoalRunning = activeGoalRunning
        self.endedWithError = endedWithError
        self.stoppedByUser = stoppedByUser
        self.awaitingUserInput = awaitingUserInput
    }
}

package enum CompletionSoundDecision: Equatable {
    case play
    case skip
}

/// Чистое решение: звук завершения играет только когда чат закончил работу
/// и нет активной цели / ошибки / остановки / ожидания пользователя
/// (запрос 2026-11-13).
package enum CompletionSoundLogic {
    /// - Input: goals of the sending chat, optional confirmed terminal goal.
    /// - Output: whether the chat can announce the end of work.
    /// - What: ordinary turns stay silent for pending, paused or active goals.
    /// - Dependencies: UserGoal.
    package static func canAnnounce(_ goals: [UserGoal], terminalID: UUID? = nil) -> Bool {
        if let terminalID {
            guard let goal = goals.first(where: { $0.id == terminalID }),
                  goal.state == .done || (goal.state == .paused && goal.lastError?.isEmpty == false)
            else { return false }
            return !goals.contains { $0.state == .active || $0.state == .pending }
        }
        return goals.allSatisfy { $0.state == .done }
    }


    /// - Input: `context` — итог хода.
    /// - Output: `.play` или `.skip`.
    /// - What: не играет звук при незавершённом ходе, ошибке, остановке, ожидании ввода или активной цели.
    /// - Dependencies: `CompletionTurnContext`, `CompletionSoundDecision`.
    package static func decide(_ context: CompletionTurnContext) -> CompletionSoundDecision {
        if !context.completed || context.awaitingUserInput || context.endedWithError
            || context.stoppedByUser || context.activeGoalRunning {
            return .skip
        }
        return .play
    }

    /// Builds the completion decision from the real goal store.
    ///
    /// - Input: home directory plus the same turn flags as `decide`.
    /// - Output: `.play` only when the turn is really finished and idle.
    /// - What: reads active goals from disk, then delegates to the pure
    ///   `decide` so every caller follows one rule (including goal finalization).
    /// - Dependencies: `GoalStore` (injected home makes this testable).
    package static func decision(homeDirectory: URL,
                         endedWithError: Bool = false,
                         stoppedByUser: Bool = false,
                         awaitingUserInput: Bool = false) -> CompletionSoundDecision {
        decide(CompletionTurnContext(
            completed: true,
            activeGoalRunning: hasActiveGoal(homeDirectory: homeDirectory),
            endedWithError: endedWithError,
            stoppedByUser: stoppedByUser,
            awaitingUserInput: awaitingUserInput
        ))
    }

    /// Есть ли активная (работающая) цель — чистое чтение хранилища.
    /// - Input: `homeDirectory` — URL
    /// - Output: Bool
    /// - What: Есть ли активная (работающая) цель — чистое чтение хранилища.
    /// - Dependencies: `GoalStore.load`
    package static func hasActiveGoal(homeDirectory: URL) -> Bool {
        GoalStore.load(homeDirectory: homeDirectory).contains { $0.state == .active }
    }
}

/// Проигрыватель звука завершения. `playIfNeeded` идемпотентен в пределах
/// `minInterval`: одно завершение хода может прийти из нескольких точек
/// (стриминг + статусное событие), но звук должен прозвучать один раз.
package final class CompletionSoundPlayer {

    /// Момент последнего звука под `Mutex` (книга, п. 4.2).
    private let lastPlayedAt = Mutex<[String: Date]>([:])
    /// Минимальный интервал между звуками, чтобы дубли одного хода не
    /// проигрывались дважды.
    private let minInterval: TimeInterval
    /// Инъекция времени и звука: тесты проверяют дедупликацию, не издавая
    /// реальных звуков и не завися от системных часов.
    private let now: () -> Date
    private let playSound: () -> Void

    package init(
        minInterval: TimeInterval = 2,
        now: @escaping () -> Date = Date.init,
        playSound: @escaping () -> Void = { ChatSound.completion.play() }
    ) {
        self.minInterval = minInterval
        self.now = now
        self.playSound = playSound
    }

    /// - Input: sending chat ID.
    /// - Output: true for the first request within this chat's interval.
    /// - What: claim the slot under lock and call the player outside it.
    /// - Dependencies: Mutex, now, playSound.
    @discardableResult
    package func playIfNeeded(sessionID: String = "") -> Bool {
        let current = now()
        let ready = lastPlayedAt.withLock { times in
            times = times.filter { current.timeIntervalSince($0.value) < minInterval }
            guard times[sessionID] == nil else { return false }
            times[sessionID] = current
            return true
        }
        if ready { playSound() }
        return ready
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: clear the deduplication window for all chats in this environment.
    /// - Dependencies: Mutex.
    package func reset() {
        lastPlayedAt.withLock { $0.removeAll() }
    }
}
