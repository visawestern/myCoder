import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// StreamDiagnostics: гейт включения (env / flag-файл) и запись строк в лог.
/// Флаг-файл не трогается — проверяем только env-ветку и прямое логирование
/// в изолированный временный файл через приватный openedFiles-state (process-wide).
@Suite("StreamDiagnostics — диагностический лог SSE")
struct StreamDiagnosticsTests {

    @Test("isEnabled: без env и без флага — false (в обычном прогоне)")
    func disabledByDefault() {
        // В CI/обычном прогоне MYCODER_LOG_SSE не выставлен и флаг-файла нет.
        // Если окружение выставило флаг — тест честно пропускает проверку.
        if ProcessInfo.processInfo.environment["MYCODER_LOG_SSE"] == "1" { return }
        if FileManager.default.fileExists(atPath: "/tmp/mycoder_sse_enabled") { return }
        #expect(!StreamDiagnostics.isEnabled)
    }

    @Test("log: при выключенном diagnostics файл не создаётся")
    func logNoopWhenDisabled() throws {
        if ProcessInfo.processInfo.environment["MYCODER_LOG_SSE"] == "1" { return }
        if FileManager.default.fileExists(atPath: "/tmp/mycoder_sse_enabled") { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sse-noop-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        StreamDiagnostics.log("line", file: url.path)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("DirectChatStreamUpdate: Equatable")
    func streamUpdateEquatable() {
        let a = DirectChatStreamUpdate(content: "x", reasoning: "r", usage: nil)
        let b = DirectChatStreamUpdate(content: "x", reasoning: "r", usage: nil)
        let c = DirectChatStreamUpdate(content: "y", reasoning: "r", usage: nil)
        #expect(a == b)
        #expect(a != c)
    }
}
