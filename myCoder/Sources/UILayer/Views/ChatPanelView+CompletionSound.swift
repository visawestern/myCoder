import SwiftUI
import AppKit

extension ChatPanelView {
    /// Играет звук завершения хода, если чат действительно закончил работу:
    /// нет активной цели, ошибки, остановки и ожидания действия пользователя.
    /// См. `CompletionSoundLogic` (запрос 2026-11-13). Вызов идемпотентен —
    /// `CompletionSoundPlayer` дедуплицирует дубли одного хода.
    @MainActor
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
            CompletionSoundPlayer.shared.playIfNeeded()
        }
    }
}
