import Foundation
import Testing
@testable import MyCoderCore

/// Аудит 5.2: общий `api-server.log` не должен расти без предела.
/// Проверка идёт на временном файле, реальный лог пользователя не трогается.
@Suite("AppLog — ограничение размера api-server.log")
struct AppLogRotationTests {

    @Test("файл за пределом уходит в .1, новая запись начинает чистый лог")
    func rotatesOverLimit() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("app-log-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("api-server.log")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        AppLog.append("old-message", to: url, maxBytes: 30, now: now)
        AppLog.append("new-message", to: url, maxBytes: 30, now: now)

        let current = try String(contentsOf: url, encoding: .utf8)
        let previous = try String(
            contentsOf: url.appendingPathExtension("1"), encoding: .utf8)
        #expect(current.contains("new-message"))
        #expect(!current.contains("old-message"))
        #expect(previous.contains("old-message"))
    }

    @Test("до предела записи дописываются, архив не создаётся")
    func appendsBelowLimit() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("app-log-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("api-server.log")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        AppLog.append("first", to: url, maxBytes: 4 * 1024, now: now)
        AppLog.append("second", to: url, maxBytes: 4 * 1024, now: now)

        let current = try String(contentsOf: url, encoding: .utf8)
        #expect(current.contains("first"))
        #expect(current.contains("second"))
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
    }
}
