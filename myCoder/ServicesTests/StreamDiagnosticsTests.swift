import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 5.3: диагностика включается настройкой и пишет в папку
/// логов с ротацией, а не в /tmp по флаг-файлу.
@Suite("Диагностика в папку логов (книга, п. 5.3)")
struct StreamDiagnosticsTests {

    @Test("Включение в настройках пишет файл в папку логов, выключение — нет")
    func settingsDriveDiagnostics() throws {
        let suite = "diagnostics-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("diag-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        var settings = AppSettings.load(from: defaults)
        settings.diagnosticsEnabled = false
        settings.save(to: defaults)
        StreamDiagnostics.log("off line", channel: .sse, homeDirectory: home, defaults: defaults, environment: [:])
        let sseURL = StreamDiagnostics.diagnosticURL(channel: .sse, homeDirectory: home)
        #expect(!FileManager.default.fileExists(atPath: sseURL.path))

        settings.diagnosticsEnabled = true
        settings.save(to: defaults)
        StreamDiagnostics.log("on line", channel: .agent, homeDirectory: home, defaults: defaults, environment: [:])
        let agentURL = StreamDiagnostics.diagnosticURL(channel: .agent, homeDirectory: home)
        let text = try String(contentsOf: agentURL, encoding: .utf8)
        #expect(text.contains("on line"))
    }

    @Test("Direct file traces include only the request and SSE byte counts")
    func directTraceMetadataContainsNoPayload() {
        let requestBody = Data("fixture request ✓".utf8)
        let streamLine = "data: пример"
        let request = StreamDiagnostics.directRequestMetadata(bodyBytes: requestBody.count)
        let frame = StreamDiagnostics.directStreamLineMetadata(bytes: streamLine.utf8.count)
        #expect(request == "[REQ] POST bodyBytes=19")
        #expect(frame == "[SSE] lineBytes=18")
        #expect(StreamDiagnostics.directRequestMetadata(bodyBytes: 0) == "[REQ] POST bodyBytes=0")
    }

    @Test("Файл диагностики лежит под ~/.mycoder/logs/diagnostics")
    func fileLocation() {
        let home = URL(fileURLWithPath: "/Users/example")
        let url = StreamDiagnostics.diagnosticURL(channel: .sse, homeDirectory: home)
        #expect(url.path.hasSuffix("/.mycoder/logs/diagnostics/sse.log"))
    }
}
