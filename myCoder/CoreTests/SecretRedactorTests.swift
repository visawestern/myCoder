import Testing
import Foundation
@testable import MyCoderCore

/// Книга улучшений, п. 8.1: ни один известный ключ не попадает в логи,
/// консоль и экспорт.
@Suite("Маскирование секретов (книга, п. 8.1)")
struct SecretRedactorTests {

    private let sampleKey = "sk-kitani-abcdef123456"

    @Test("Зарегистрированный ключ маскируется с узнаваемым префиксом")
    func registeredKeyIsMasked() {
        SecretRedactor.register(sampleKey)
        let text = SecretRedactor.redact("ключ: \(sampleKey) конец")
        #expect(!text.contains("abcdef123456"))
        #expect(text.contains("sk-kit…[masked]"))
    }

    @Test("Ключ внутри JSON-тела ошибки маскируется")
    func keyInJSONBody() {
        let text = SecretRedactor.redact(#"{"error":"bad","api_key":"sk-live-0123456789abcdef"}"#)
        #expect(!text.contains("0123456789abcdef"))
        #expect(text.contains("[masked]"))
    }

    @Test("Bearer-заголовок и префиксы провайдеров маскируются")
    func bearerAndProviderPrefixes() {
        #expect(!SecretRedactor.redact("Authorization: Bearer abcdefgh12345678").contains("abcdefgh12345678"))
        #expect(!SecretRedactor.redact("nvapi-ABCDEFGH12345678").contains("ABCDEFGH12345678"))
        #expect(!SecretRedactor.redact("gsk_ABCDEFGH12345678").contains("ABCDEFGH12345678"))
        #expect(!SecretRedactor.redact("AIzaSyA1234567890abcdefghij").contains("SyA1234567890abcdefghij"))
    }

    @Test("Обычный текст не портится")
    func plainTextUntouched() {
        let text = "saved 3 todos; read 12 files in 0.4 s"
        #expect(SecretRedactor.redact(text) == text)
    }

    @Test("Файловый лог пишет уже замаскированную строку")
    func logFileMasksSecrets() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("redact-log-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("api.log")
        SecretRedactor.register(sampleKey)
        LogFile.append("request with \(sampleKey) failed\n", to: url)
        let written = try String(contentsOf: url, encoding: .utf8)
        #expect(!written.contains("abcdef123456"))
        #expect(written.contains("[masked]"))
    }
}
