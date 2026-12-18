import Foundation
import Combine

import MyCoderCore
import MyCoderStorage
/// Единое состояние хода по сессии (книга, п. 4.3): индикатор «Генерация…»,
/// консоль и статус читают его, а не набор флагов. Обновляется событиями
/// `TurnEngine` через `DirectTurnPhaseLogic`.
@MainActor
package final class TurnPhaseCenter: ObservableObject {
    package static let shared = TurnPhaseCenter()

    @Published package private(set) var phases: [String: TurnPhase] = [:]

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

    /// - Input: id сессии.
    /// - Output: подпись индикатора («streaming…», «running grep…») или nil.
    /// - What: у терминальных фаз подписи нет.
    /// - Dependencies: `TurnPhase.label`.
    package func label(for sessionID: String?) -> String? {
        phase(for: sessionID)?.label
    }
}
