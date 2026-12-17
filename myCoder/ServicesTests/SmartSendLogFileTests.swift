import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Audit 2026-12-11, F49: the SmartSend log is size-capped and the direct
/// API client logs no request body or query.
@MainActor
@Suite("SmartSend log — rotation and redaction (F49)")
struct SmartSendLogFileTests {

    @Test("файл больше предела уходит в .1, новая строка пишется в чистый файл")
    func rotatesOverLimit() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("smartsend-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("smartsend.log")

        SmartSendLogFile.append("0123456789\n", to: url, maxBytes: 12)
        SmartSendLogFile.append("next\n", to: url, maxBytes: 12)

        #expect(try String(contentsOf: url, encoding: .utf8) == "next\n")
        let previous = url.appendingPathExtension("1")
        #expect(try String(contentsOf: previous, encoding: .utf8) == "0123456789\n")
    }

    @Test("в лог попадает адрес без query, фрагмента и логина")
    func loggableEndpointDropsSecrets() {
        let url = URL(string: "https://user:pw@chat.example.com/api/send?token=abc#x")
        #expect(DirectWebAPIClient.loggableEndpoint(url) == "https://chat.example.com/api/send")
        #expect(DirectWebAPIClient.loggableEndpoint(nil) == "nil")
    }
}
