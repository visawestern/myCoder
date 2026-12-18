import Foundation
import MyCoderCore
import MyCoderStorage

/// Ленивый старт движка: мосты запрашивают его через этот протокол, чтобы
/// юнит-тесты могли подменить реальный EngineStatusCenter фейком.
@MainActor
package protocol EngineBootstrapping: Sendable {
    var isReady: Bool { get }
    /// - Input: none.
    /// - Output: none; throws when the engine cannot start.
    /// - What: запуск движка браузера (идемпотентно при готовности).
    /// - Dependencies: none.
    func start() async
}

extension EngineStatusCenter: EngineBootstrapping {}
