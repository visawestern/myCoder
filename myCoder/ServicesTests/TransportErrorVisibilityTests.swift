import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
import MyCoderTestSupport

/// Пункты 5.1 и 8.1: сбой виден в обычном логе без фрагментов ответа.
/// Проверяется task-local шов и отдельный синтетический журнал, без сети.
@Suite("Транспорты: диагностика разбора без содержимого ответа")
struct TransportErrorVisibilityTests {

    @Test("Нечитаемый HTML: в диагностике только размер и категория", arguments: [false, true])
    func htmlFailureLogsMetadataOnly(registered: Bool) throws {
        let tail = UUID().uuidString
        let fixture = "fixture-\"\\/\n🐾\(tail)"
        if registered { SecretRedactor.register(fixture) }
        let body = Data("<html><body>502 Bad Gateway \(fixture)</body></html>".utf8)
        let lines = SendableBox<[String]>([])
        let result = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            DirectChatClient.parseResponse(body)
        }
        #expect(result == nil)
        #expect(DirectChatClient.failure(forUnparsedBody: body) == .decode)
        let recorded = lines.value
        #expect(recorded.count == 1)
        let line = try #require(recorded.first)
        #expect(line == "⚠️ Parse provider response (\(body.count) bytes) failed: decode")
        #expect(!line.contains("502 Bad Gateway") && !line.contains(tail))
    }

    @Test("Файл общего журнала маскирует исходное и обе JSON-формы тестового значения")
    func applicationLogMasksRegisteredSyntheticValuesOnDisk() throws {
        let tail = UUID().uuidString
        let fixture = "fixture-\"\\/\n🐾\(tail)"
        SecretRedactor.register(fixture)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mycoder-log-fixture-\(UUID())")
        let file = folder.appendingPathComponent("diagnostics.log")
        defer { try? FileManager.default.removeItem(at: folder) }
        let date = Date(timeIntervalSince1970: 0)

        AppLog.append("plain check: \(fixture)", to: file, maxBytes: 8192, now: date)
        for options: JSONSerialization.WritingOptions in [[], .withoutEscapingSlashes] {
            let data = try JSONSerialization.data(withJSONObject: ["detail": fixture, "context": "Пример"],
                                                  options: options)
            AppLog.append("json check: " + String(decoding: data, as: UTF8.self),
                          to: file, maxBytes: 8192, now: date)
        }

        let written = try String(contentsOf: file, encoding: .utf8)
        let lines = written.split(separator: "\n")
        #expect(lines.count == 3)
        #expect(!written.contains(tail))
        #expect(lines.first?.contains("plain check: ") == true)
        #expect(lines.first?.contains("[masked]") == true)
        for line in lines.dropFirst() {
            let prefix = try #require(line.range(of: "json check: "))
            let data = Data(line[prefix.upperBound...].utf8)
            let object = try JSONDecoder().decode([String: String].self, from: data)
            #expect(object["context"] == "Пример")
            #expect(object["detail"]?.contains("[masked]") == true)
        }
    }

    @Test("Нормальный ответ разбирается без строк в логе")
    func validBodyLogsNothing() {
        let body = Data(#"{"choices":[{"message":{"content":"hi"},"finish_reason":"stop"}]}"#.utf8)
        let lines = SendableBox<[String]>([])
        let result = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            DirectChatClient.parseResponse(body)
        }
        #expect(result?.content == "hi")
        #expect(lines.value.isEmpty)
    }
}
