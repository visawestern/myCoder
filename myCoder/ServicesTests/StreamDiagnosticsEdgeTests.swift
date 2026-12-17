import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Ветви `StreamDiagnostics` через подменяемое окружение и настройку.
/// Логи пишутся в уникальную временную папку и удаляются.
@Suite("Диагностика SSE — ветви включения и записи")
struct StreamDiagnosticsEdgeTests {

    @Test("diagnosticsEnabled: env=1 включает; env=0 без настройки выключает")
    func isEnabledEnvBranches() {
        let suite = "diag-edge-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(StreamDiagnostics.diagnosticsEnabled(
            defaults: defaults, environment: ["MYCODER_LOG_SSE": "1"]))
        #expect(!StreamDiagnostics.diagnosticsEnabled(
            defaults: defaults, environment: ["MYCODER_LOG_SSE": "0"]))
    }

    @Test("log: пишет строку в файл канала при включённой диагностике")
    func logWritesLine() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("diag-edge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = ["MYCODER_LOG_SSE": "1"]
        StreamDiagnostics.log("line-one", channel: .sse, homeDirectory: home, environment: environment)
        StreamDiagnostics.log("line-two", channel: .sse, homeDirectory: home, environment: environment)
        let file = StreamDiagnostics.diagnosticURL(channel: .sse, homeDirectory: home)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("line-one"))
        #expect(text.contains("line-two"))
    }
}
