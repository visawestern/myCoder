import Foundation

import MyCoderCore
import MyCoderStorage
/// Решение при занятом порту движка (owner 2026-12-15): живой AntiBrowser
/// на порту — подключаемся по API и не закрываем его; чужой сервер —
/// прежний отказ; молчащий порт — свой запуск.
package enum BrowserProcessAdoptLogic {

    package enum Decision: Equatable {
        /// Подключиться к уже живому AntiBrowser по API.
        case adopt
        /// Порт занят чужой программой — отказ.
        case refusePortOccupied
        /// Порт свободен — запускать свой движок.
        case launch
    }

    /// - Input: порт, PID из lock-файла, жив ли свой процесс, тело /version.
    /// - Output: `.adopt` / `.refusePortOccupied` / `.launch`.
    /// - What: свой живой процесс → adopt; живой AntiBrowser по /version →
    ///   adopt; живой чужой сервер → отказ; нет ответа → launch.
    /// - Dependencies: сеть — только тело, переданное вызывающим.
    package static func decide(port: Int, lockPID: Int32?, ownedAlive: Bool, versionBody: String?) async -> Decision {
        if ownedAlive { return .adopt }
        guard let versionBody else { return .launch }
        return isAntiBrowserVersionBody(versionBody) ? .adopt : .refusePortOccupied
    }

    /// Живой ли это AntiBrowser по телу `/version`.
    ///
    /// - Input: тело ответа или nil.
    /// - Output: true только при `"name":"AntiBrowser"`.
    /// - What: строгий разбор JSON, без эвристик по подстроке.
    /// - Dependencies: нет.
    package static func isAntiBrowserVersionBody(_ body: String?) -> Bool {
        guard let body, let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return object["name"] as? String == "AntiBrowser"
    }

    /// Записать PID живого движка в lock-файл профиля.
    ///
    /// - Input: PID и URL lock-файла.
    /// - Output: none.
    /// - What: атомарно пишет «PID\n» — маркер владения для следующих запусков.
    /// - Dependencies: файловая система.
    package static func writeLock(pid: Int32, to url: URL) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try? "\(pid)\n".write(to: url, atomically: true, encoding: .utf8)
    }
}
