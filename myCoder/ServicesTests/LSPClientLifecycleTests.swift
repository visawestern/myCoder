import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие жизненного цикла LSP без реального language server: реестр
/// процессов, отказы не запущенного клиента, ошибки типов и URI документа.
///
/// Входы: `LSPClient.Configuration` с несуществующим исполняемым файлом
/// (запуск обязан падать до любого запроса), реальные пути во временном
/// каталоге.
/// Выходы: проверенные отчёты диагностики, типы ошибок и состояние реестра.
@Suite("LSPClient — жизненный цикл без сервера")
struct LSPClientLifecycleTests {

    private func makeConfig(_ executable: String = "/nonexistent/sourcekit-lsp") -> LSPClient.Configuration {
        LSPClient.Configuration(
            serverID: "swift-test",
            executable: executable,
            arguments: [],
            projectRoot: FileManager.default.temporaryDirectory.path,
            requestTimeout: 1,
            diagnosticsTimeout: 1
        )
    }

    // MARK: - process registry

    @Test("LSPProcessRegistry: register/unregister/terminateAll без процессов")
    func processRegistry() {
        // terminateAll с пустым набором безопасен (никакого kill).
        LSPProcessRegistry.shared.terminateAll()

        LSPProcessRegistry.shared.register(Int32.max)
        LSPProcessRegistry.shared.unregister(Int32.max)
        // Повторное снятие не катал.
        LSPProcessRegistry.shared.unregister(Int32.max)
        LSPProcessRegistry.shared.terminateAll()
        #expect(Bool(true))
    }

    // MARK: - not-running client

    @Test("start: несуществующий исполняемый файл — отказ")
    func startMissingExecutable() async {
        let client = LSPClient(configuration: makeConfig())
        do {
            try await client.start()
            Issue.record("start unexpectedly succeeded")
        } catch {
            #expect(error is LSPClientError)
        }
    }

    @Test("diagnostics без запуска: отчёт с timedOut")
    func diagnosticsNotRunning() async {
        let client = LSPClient(configuration: makeConfig())
        let report = await client.diagnostics(forPath: "/tmp/a.swift", timeout: 0.1)
        #expect(report.path == "/tmp/a.swift")
        #expect(report.diagnostics.isEmpty)
        #expect(report.timedOut)
    }

    @Test("references/completion без запуска: ошибка клиента")
    func navigationNotRunning() async {
        let client = LSPClient(configuration: makeConfig())
        do {
            _ = try await client.references(path: "/tmp/a.swift", line: 1, column: 1)
            Issue.record("references unexpectedly succeeded")
        } catch {
            #expect(error is LSPClientError)
        }
        do {
            _ = try await client.completion(path: "/tmp/a.swift", line: 1, column: 1)
            Issue.record("completion unexpectedly succeeded")
        } catch {
            #expect(error is LSPClientError)
        }
    }

    @Test("shutdown без запуска: не бросает")
    func shutdownNotRunning() async {
        let client = LSPClient(configuration: makeConfig())
        await client.shutdown()
        #expect(Bool(true))
    }

    // MARK: - errors & URI

    @Test("LSPClientError: все описания непустые")
    func errorDescriptions() {
        let cases: [LSPClientError] = [
            .executableNotFound("/x/sourcekit-lsp"),
            .launchFailed("no binary"),
            .notRunning,
            .encodingFailed("initialize"),
            .writeFailed,
            .timeout("initialize"),
            .serverError("boom"),
            .unsupportedLanguage("/x/a.zzz"),
            .documentReadFailed("/x/missing.swift")
        ]
        for error in cases {
            #expect(error.errorDescription?.isEmpty == false)
            #expect(error.errorDescription == error.errorDescription)
        }
        // Каждое сообщение описывает свою причину.
        #expect(LSPClientError.executableNotFound("/x/sourcekit-lsp")
            .errorDescription?.contains("/x/sourcekit-lsp") == true)
        #expect(LSPClientError.notRunning.errorDescription == "language server is not running")
    }

    @Test("LSPDocumentURI.make: файловый URI с экранированием")
    func documentURI() {
        let uri = LSPDocumentURI.make(path: "/tmp/a b#c.swift")
        #expect(uri.hasPrefix("file://"))
        #expect(uri.contains("a%20b"))
        // Решётка тоже экранируется (%23) — иначе URI распался бы на фрагмент.
        #expect(uri.contains("%23"))
    }
}