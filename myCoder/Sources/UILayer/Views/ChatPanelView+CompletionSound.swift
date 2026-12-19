import SwiftUI
import AppKit

extension ChatPanelView {
    /// Играет звук завершения хода, если чат действительно закончил работу:
    /// нет активной цели, ошибки, остановки и ожидания действия пользователя.
    /// См. `CompletionSoundLogic` (запрос 2026-11-13). Вызов идемпотентен —
    /// `CompletionSoundPlayer` дедуплицирует дубли одного хода.
    @MainActor
    /// - Input: флаги окончания хода: ошибка, остановка пользователем, ожидание ввода.
    /// - Output: нет.
    /// - What: играет звук завершения только когда чат реально закончил работу.
    /// - Dependencies: `CompletionSoundLogic`, `CompletionSoundPlayer`.
    package func playCompletionSoundIfIdle(endedWithError: Bool = false,
                                   stoppedByUser: Bool = false,
                                   awaitingUserInput: Bool = false) {
        let verdict = CompletionSoundLogic.decision(
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
            endedWithError: endedWithError,
            stoppedByUser: stoppedByUser,
            awaitingUserInput: awaitingUserInput
        )
        if verdict == .play {
            appState.environment.completionSound.playIfNeeded()
        }
    }
}
