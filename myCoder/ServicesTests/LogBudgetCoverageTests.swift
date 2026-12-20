import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderServicesLogging

/// Книга улучшений, п. 5.2 (аудит 18.12): общий бюджет 50 МБ действует для
/// всех писателей приложения без отдельной настройки каждого — и для сырой
/// диагностики `StreamDiagnostics` (DirectChatStreamer), и для консоли чатов,
/// и для аудита хранилища.
@Suite("LogBudget — все писатели приложения под общим бюджетом")
struct LogBudgetCoverageTests {

    @Test("файлы всех писателей лежат под бюджетом папки логов приложения")
    func everyWriterIsInsideAppBudget() {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-budget-cover-\(UUID().uuidString)", isDirectory: true)
        let expected = LogBudget.appLogs(homeDirectory: home).key
        let files = [
            StreamDiagnostics.diagnosticURL(channel: .sse, homeDirectory: home),
            StreamDiagnostics.diagnosticURL(channel: .agent, homeDirectory: home),
            StorageAuditLog.logURL(homeDirectory: home)
        ]
        for url in files {
            #expect(LogBudget.enclosing(url)?.key == expected, "\(url.lastPathComponent)")
        }
        // Общий приёмник консоли чатов пишет в настоящую папку логов приложения.
        let realHome = FileManager.default.homeDirectoryForCurrentUser
        let chatFile = ChatConsoleFileSink.appLogs(homeDirectory: realHome).directory
            .appendingPathComponent("chat-1.log")
        #expect(LogBudget.enclosing(chatFile)?.key == LogBudget.appLogs(homeDirectory: realHome).key)
    }

    @Test("диагностика стрима без настройки бюджета: старый архив больше 50 МБ уходит при первой строке")
    func diagnosticsWriteEnforcesDefaultBudget() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-budget-diag-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = MyCoderPaths.logsDir(homeDirectory: home)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        // Разреженный файл: на диске почти пуст, а размер — 51 МБ, как у
        // архива, оставленного версией без общего бюджета.
        let legacy = logs.appendingPathComponent("api-server.log.4")
        #expect(FileManager.default.createFile(atPath: legacy.path, contents: nil))
        let handle = try FileHandle(forWritingTo: legacy)
        try handle.truncate(atOffset: 51 * 1024 * 1024)
        try handle.close()
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: legacy.path)

        StreamDiagnostics.log("fresh sse line", channel: .sse, homeDirectory: home,
                              environment: ["MYCODER_LOG_SSE": "1"])

        #expect(!FileManager.default.fileExists(atPath: legacy.path), "старейший архив удалён")
        let sse = StreamDiagnostics.diagnosticURL(channel: .sse, homeDirectory: home)
        #expect(try String(contentsOf: sse, encoding: .utf8).contains("fresh sse line"))
    }
}
