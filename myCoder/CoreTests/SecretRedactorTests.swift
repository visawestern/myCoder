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

    @Test("Cached rules mask registered and unregistered secrets in concurrent nested lines")
    func cachedRulesMaskConcurrentNestedDiagnostics() async {
        let registered = "fixtureOpaque-\(UUID().uuidString)/данные"
        SecretRedactor.register(registered)
        let rendered = await withTaskGroup(of: String.self) { group in
            for index in 0..<32 {
                group.addTask {
                    SecretRedactor.redact(
                        #"{"nest":{"note":"\#(registered)","authorization":"bEaReR syntheticToken\#(index)012345"}}"#
                    )
                }
            }
            var lines: [String] = []
            for await line in group { lines.append(line) }
            return lines
        }
        let expected = #"{"nest":{"note":"\#(SecretRedactor.mask(registered))","authorization":"bEaReR …[masked]"}}"#
        #expect(rendered.count == 32)
        #expect(rendered.allSatisfy { $0 == expected })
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


    @Test("File logs redact escaped secrets and keep unrelated JSON fields", arguments: [false, true])
    func escapedSecretsNeverReachFileRecords(withoutEscapingSlashes: Bool) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("redact-escaped-log-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.log")
        let suffix = "fake-only-\(UUID().uuidString)"
        let secret = "fixture\"\\/\n雪-" + suffix
        let ordinary = "Keep \"quotation\" / \\ and\na separate line."
        SecretRedactor.register(secret)

        let options: JSONSerialization.WritingOptions = withoutEscapingSlashes ? [.withoutEscapingSlashes] : []
        let raw = try JSONSerialization.data(withJSONObject: ["sample": secret, "ordinary": ordinary],
                                             options: options)
        let escaped = try JSONSerialization.data(withJSONObject: secret,
                                                 options: options.union(.fragmentsAllowed))
        try LogFile.appendThrowing("plain \(secret) tail\n", to: url)
        try LogFile.appendThrowing(String(decoding: raw, as: UTF8.self) + "\n", to: url)

        let written = try String(contentsOf: url, encoding: .utf8)
        #expect(!written.contains(secret))
        #expect(!written.contains(String(decoding: escaped, as: UTF8.self)))
        #expect(!written.contains(suffix))
        let lines = written.split(separator: "\n")
        try #require(lines.count == 2)
        #expect(lines[0] == "plain \(SecretRedactor.mask(secret)) tail")
        let decoded = try #require(JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: String])
        #expect(decoded["sample"] == SecretRedactor.mask(secret))
        #expect(decoded["ordinary"] == ordinary)
    }

    /// Книга, п. 4.2: реестр ключей под `Mutex`. Ключей 100, а не 1 000:
    /// реестр общий на процесс, и каждый лишний ключ замедляет `redact`
    /// во всех остальных тестах.
    @Test("Параллельная регистрация ключей не теряет ни одного")
    func concurrentRegistrationKeepsEveryKey() async {
        let keys = (0..<100).map { "stress-key-\($0)-\(UUID().uuidString.prefix(8))" }
        await withTaskGroup(of: Void.self) { group in
            for key in keys {
                group.addTask { SecretRedactor.register(key) }
            }
        }
        let text = SecretRedactor.redact(keys.joined(separator: " "))
        let leaked = keys.filter { text.contains($0) }
        #expect(leaked.isEmpty)
    }

    /// Книга, п. 4.2: запись лога под `Mutex` — 1 000 параллельных строк.
    @Test("Параллельная запись в файловый лог не теряет строк")
    func concurrentLogAppendsKeepEveryLine() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-stress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("stress.log")
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<1_000 {
                group.addTask { LogFile.append("line \(index)\n", to: url) }
            }
        }
        let lines = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
        #expect(lines.count == 1_000)
        #expect(Set(lines).count == 1_000)
    }
}
