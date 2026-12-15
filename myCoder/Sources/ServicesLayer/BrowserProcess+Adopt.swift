import Foundation
import Darwin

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

    /// Свободный TCP-порт для тестов adopt-логики (bind 0 → система выбирает).
    ///
    /// - Input: нет входов.
    /// - Output: свободный номер порта.
    /// - What: открывает сокет на 0 и читает назначенный порт.
    /// - Dependencies: POSIX sockets.
    package static func freePort() -> Int {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return 55390 }
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return 55390 }
        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard got == 0 else { return 55390 }
        return Int(UInt16(bigEndian: boundAddr.sin_port))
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
