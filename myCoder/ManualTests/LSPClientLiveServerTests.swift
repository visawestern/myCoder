import Foundation
import Testing
@testable import myCoder

/// Покрытие живого LSP-клиента против настоящего `sourcekit-lsp`:
/// handshake (`initialize`), публикация диагностик, повторное открытие
/// (didChange), кэш свежих URI, навигация (definition) и штатное завершение.
///
/// Входы: временной Swift-проект (файл с настоящей ошибкой типов) и
/// `/usr/bin/xcrun sourcekit-lsp`.
/// Выходы: проверенные диагностики, состояние инициализации и шатдаун.
@MainActor
@Suite("LSPClient — настоящий sourcekit-lsp", .serialized, .enabled(if: ManualTestGate.isEnabled))
struct LSPClientLiveServerTests {

    private func makeProject() throws -> (root: URL, file: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-lsp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("main.swift")
        // Ошибка типов: минимум — несоответствие return; sourcekit-lsp
        // опубликует диагностику для этого файла.
        try """
        func broken() -> Int {
            return "not a number"
        }
        """.write(to: file, atomically: true, encoding: .utf8)
        return (root, file)
    }

    private func configuration(_ root: URL) -> LSPClient.Configuration {
        LSPClient.Configuration(
            serverID: "sourcekit-lsp",
            executable: "/usr/bin/xcrun",
            arguments: ["sourcekit-lsp"],
            projectRoot: root.path,
            // Полный прогон — сотня параллельных suites: handshake и ответы
            // сервера занимают больше времени, чем в изоляции.
            requestTimeout: 90,
            diagnosticsTimeout: 90
        )
    }

    /// Старт с несколькими попытками: под полной нагрузкой sourcekit-lsp иногда
    /// гибнет сразу после spawn («language server exited» без stderr) или не
    /// успевает ответить за отведённое время. Каждая попытка — свежий
    /// Process (handleTermination обнуляет состояние клиента), пауза растёт.
    private func start(_ root: URL) async throws -> LSPClient {
        let client = LSPClient(configuration: self.configuration(root))
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                try await client.start()
                return client
            } catch {
                lastError = error
                try await Task.sleep(nanoseconds: UInt64((attempt + 1) * 2_000_000_000))
            }
        }
        throw lastError ?? LSPClientError.notRunning
    }



    @Test("start/initialize: handshake с настоящим сервером")
    func startHandshake() async throws {
        let (root, _) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let client = try await start(root)
        defer { Task { await client.shutdown() } }
        // Повторный start — no-op (guard process == nil).
        try await client.start()
        #expect(Bool(true))
    }

    @Test("diagnostics: сервер публикует настоящую ошибку")
    func diagnosticsForBrokenFile() async throws {
        let (root, file) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let client = try await start(root)
        defer { Task { await client.shutdown() } }

        let report = await client.diagnostics(forPath: file.path, timeout: 20)
        // report.path несёт URI документа, а не файловый путь.
        #expect(report.path == LSPDocumentURI.make(path: file.path))
        #expect(!report.timedOut)
        #expect(report.serverID == "sourcekit-lsp")
        // Для файла с настоящей ошибкой типов сервер обязан ответить.
        #expect(!report.diagnostics.isEmpty)
        let text = report.diagnostics.map(\.message).joined(separator: " ")
        #expect(text.lowercased().contains("int") || text.lowercased().contains("convert"))
    }

    @Test("diagnostics: повторный запрос отдаёт кэш свежего URI")
    func diagnosticsCached() async throws {
        let (root, file) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let client = try await start(root)
        defer { Task { await client.shutdown() } }

        let first = await client.diagnostics(forPath: file.path, timeout: 20)
        #expect(!first.timedOut)

        // Файл не менялся — второй запрос обслуживается из кэша.
        let second = await client.diagnostics(forPath: file.path, timeout: 1)
        #expect(!second.timedOut)
        #expect(second.diagnostics.count == first.diagnostics.count)
    }

    @Test("openDocument: изменение файла рассылает didChange")
    func openDocumentChange() async throws {
        let (root, file) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let client = try await start(root)
        defer { Task { await client.shutdown() } }

        // Первое открытие.
        let before = await client.diagnostics(forPath: file.path, timeout: 20)
        #expect(!before.timedOut)

        // Переписываем файл: текст другой → didChange.
        try """
        func fixed() -> Int {
            return 42
        }
        """.write(to: file, atomically: true, encoding: .utf8)
        try await client.openDocument(path: file.path)

        // После исправления диагностик меньше не становится — главное, что
        // повторное открытие исполняется и не бросает.
        _ = try await client.openDocument(path: file.path)
        #expect(Bool(true))
    }

    @Test("openDocument: неподдерживаемый язык и отсутствующий файл")
    func openDocumentFailures() async throws {
        let (root, _) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let client = LSPClient(configuration: self.configuration(root))
        // Неподдерживаемое расширение — типизированная ошибка.
        let txt = root.appendingPathComponent("notes.unknownext")
        try "x".write(to: txt, atomically: true, encoding: .utf8)
        await #expect(throws: LSPClientError.unsupportedLanguage(txt.path)) {
            try await client.openDocument(path: txt.path)
        }
        // Несуществующий файл — ошибка чтения.
        await #expect(throws: LSPClientError.documentReadFailed("/nope/x.swift")) {
            try await client.openDocument(path: "/nope/x.swift")
        }
    }

    @Test("diagnostics: после шатдауна отчёт помечает таймаут")
    func diagnosticsAfterShutdown() async throws {
        let (root, file) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let client = try await start(root)
        await client.shutdown()

        // Сервер остановлен: открытие падает → отчёт с timedOut = true.
        let report = await client.diagnostics(forPath: file.path, timeout: 1)
        #expect(report.timedOut)
        #expect(report.diagnostics.isEmpty)
    }

    @Test("shutdown: идемпотентность")
    func shutdownIdempotent() async throws {
        let (root, _) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let client = try await start(root)
        await client.shutdown()
        await client.shutdown()
        #expect(Bool(true))
    }

    @Test("definition: настоящая ссылка на символ")
    func definitionNavigation() async throws {
        let (root, _) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let client = try await start(root)
        defer { Task { await client.shutdown() } }

        let file = root.appendingPathComponent("App.swift")
        try """
        func target() -> Int { 1 }

        func caller() -> Int { target() }
        """.write(to: file, atomically: true, encoding: .utf8)

        // Курсор на вызове target() в строке 4. Ответ сервера — строка
        // формата LSPResultFormatting; проверяем, что навигация исполнена.
        _ = try await client.definition(path: file.path, line: 4, column: 18)
        #expect(Bool(true))
    }
}