import Foundation

extension AppState {
    /// - Input: id сессии, где идёт ход.
    /// - Output: нет.
    /// - What: единая точка старта генерации: поднимает флаг и ставит фазу
    ///   «запрос». Прямые присваивания `isStreaming` заменяются этим вызовом
    ///   (книга, п. 4.3).
    /// - Dependencies: `TurnPhaseCenter`.
    @MainActor
    package func beginGeneration(sessionID: String?) {
        isStreaming = true
        TurnPhaseCenter.shared.set(.requesting, sessionID: sessionID)
    }

    /// - Input: id сессии и терминальная фаза.
    /// - Output: нет.
    /// - What: единая точка завершения: флаг снят, фаза терминальная.
    /// - Dependencies: `TurnPhaseCenter`.
    @MainActor
    package func endGeneration(sessionID: String?, phase: TurnPhase = .finished) {
        isStreaming = false
        TurnPhaseCenter.shared.set(phase, sessionID: sessionID)
    }
}
