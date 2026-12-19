import Foundation
import Observation

import MyCoderCore

/// Единое состояние хода по сессии (книга, п. 4.3): индикатор «Генерация…»
/// читает его, а не набор флагов. Обновляется событиями `TurnEngine` через
/// `DirectTurnPhaseLogic`; консоль и статус ещё на `GenerationLogStore`.
/// Один центр на `AppEnvironment` (книга, п. 3.4); `@Observable`: вью,
/// прочитавшая фазу, перерисуется при её смене.
@MainActor
@Observable
package final class TurnPhaseCenter {
    package private(set) var phases: [String: TurnPhase] = [:]

    package init() {}

    /// - Input: фаза и id сессии.
    /// - Output: нет.
    /// - What: запоминает последнюю фазу сессии (без сессии ничего не пишет).
    /// - Dependencies: нет.
    package func set(_ phase: TurnPhase, sessionID: String?) {
        guard let sessionID, !sessionID.isEmpty else { return }
        phases[sessionID] = phase
    }

    /// - Input: id сессии.
    /// - Output: последняя фаза или nil.
    /// - What: чтение для индикатора.
    /// - Dependencies: нет.
    package func phase(for sessionID: String?) -> TurnPhase? {
        guard let sessionID else { return nil }
        return phases[sessionID]
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: забыть все фазы (выход или тесты).
    /// - Dependencies: нет.
    package func reset() {
        phases.removeAll()
    }

    /// - Input: id сессии.
    /// - Output: подпись индикатора («streaming…», «running grep…») или nil.
    /// - What: у терминальных фаз подписи нет.
    /// - Dependencies: `TurnPhase.label`.
    package func label(for sessionID: String?) -> String? {
        phase(for: sessionID)?.label
    }
}
