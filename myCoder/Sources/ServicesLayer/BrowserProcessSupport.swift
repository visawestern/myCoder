import Foundation

import MyCoderCore
import MyCoderStorage


package enum BrowserProcessError: LocalizedError {
    case portOccupied(port: Int)
    case timeout(seconds: TimeInterval)
    case exitedEarly

    package var errorDescription: String? {
        switch self {
        case .portOccupied(let port):
            return "Порт \(port) занят другим браузером. Закройте его или смените порты в настройках myCoder."
        case .timeout(let seconds):
            return "Браузер не стал доступен за \(Int(seconds)) с."
        case .exitedEarly:
            return "Браузер завершился сразу после запуска."
        }
    }
}

/// Режим запуска движка AntiBrowser (owner directive 2026-12-03, вариант B):
/// headless для рабочих сессий, видимое окно только для явного «Войти».
package enum BrowserLaunchModeLogic {
    /// Флаг безоконного режима Chromium.
    package static let headlessFlag = "--headless=new"

    /// Нужен ли безоконный режим.
    ///
    /// - Parameter isLoginRequest: запуск ради явного входа пользователя.
    ///   Тогда движок обязан быть видимым — иначе вводить логин негде.
    /// - Input: `isLoginRequest` — Bool
    /// - Output: Bool
    /// - What: Нужен ли безоконный режим.
    /// - Dependencies: нет
    package static func isHeadless(isLoginRequest: Bool) -> Bool {
        !isLoginRequest
    }
}
