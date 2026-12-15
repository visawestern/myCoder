import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `StreamDiagnostics` через env-шов `MYCODER_LOG_SSE`
/// (ENV process-local, восстанавливается в defer). Логи пишутся в уникальный
/// файл /tmp и удаляются — тестовый мусор не остаётся.
@Suite("Диагностика SSE — ветви включения и записи", .serialized)
struct StreamDiagnosticsEdgeTests {

    @Test("isEnabled: env=1 включает; env=something выключает")
    func isEnabledEnvBranches() {
        let old = ProcessInfo.processInfo.environment["MYCODER_LOG_SSE"]
        defer {
            if let old {
                setenv("MYCODER_LOG_SSE", old, 1)
            } else {
                unsetenv("MYCODER_LOG_SSE")
            }
        }
        setenv("MYCODER_LOG_SSE", "1", 1)
        #expect(StreamDiagnostics.isEnabled)
        setenv("MYCODER_LOG_SSE", "0", 1)
        // Флаг-файл может существовать от live-прогона — проверяем только
        // что env "0" сам по себе не включает.
        #expect(StreamDiagnostics.isEnabled == FileManager.default.fileExists(atPath: "/tmp/mycoder_sse_enabled"))
    }

    @Test("log: пишет строку в уникальный файл при включённой диагностике")
    func logWritesLine() throws {
        let old = ProcessInfo.processInfo.environment["MYCODER_LOG_SSE"]
        defer {
            if let old { setenv("MYCODER_LOG_SSE", old, 1) } else { unsetenv("MYCODER_LOG_SSE") }
        }
        let file = "/tmp/mycoder-sse-test-\(UUID().uuidString).log"
        defer { try? FileManager.default.removeItem(atPath: file) }
        setenv("MYCODER_LOG_SSE", "1", 1)
        StreamDiagnostics.log("line-one", file: file)
        StreamDiagnostics.log("line-two", file: file)
        let text = try String(contentsOfFile: file, encoding: .utf8)
        #expect(text.contains("line-one"))
        #expect(text.contains("line-two"))
    }
}
