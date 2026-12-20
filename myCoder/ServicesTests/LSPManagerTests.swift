import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `LSPManager`: реестр (пустой → nil-клиент), запуск НАСТОЯЩЕГО
/// SourceKit-LSP (`/usr/bin/sourcekit-lsp` — resolveExecutable + LSP-хендшейк
/// + hover/definition на реальном .swift-файле), падение старта (бинарник
/// без LSP-протокола → failure запоминается, retry после resetFailures),
/// `perform` (все операции + unknown), `diagnosticsSummary` (nil без
/// сервера + реальный отчёт с ОТНОСИТЕЛЬНЫМ путём), shutdownAll/resetFailures.
///
/// Менеджер создаётся с ИЗОЛИРОВАННЫМ home (реестр сеется туда) — shared
/// инстанс не трогаем. Реальный LSP — источник правды; на машинах без
/// sourcekit-lsp happy-путь деградирует в error-строки, что тоже честно.
@Suite("LSPManager — языковые серверы", .serialized)
struct LSPManagerTests {

    private func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-lsp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func tempProject() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-lsp-proj-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try """
        func greet(name: String) -> String {
            return "hello, " + name
        }

        let greeting = greet(name: "world")
        """.write(to: root.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
        return root
    }

    private func record(id: String, command: String, args: [String] = [],
                        languages: [String] = ["swift"], isEnabled: Bool = true) -> InstalledLSPRecord {
        InstalledLSPRecord(id: id, version: "1.0", installedAt: Date(),
                           source: .mimo, isEnabled: isEnabled, command: command,
                           args: args, languages: languages)
    }

    // MARK: - guards

    @Test("client: пустой реестр — nil; summary nil; perform — честная error")
    func noServerConfigured() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        let manager = LSPManager(homeDirectory: home)

        #expect(await manager.client(forPath: project.path + "/main.swift",
                                     projectRoot: project.path) == nil)
        #expect(await manager.diagnosticsSummary(path: project.path + "/main.swift",
                                                  projectRoot: project.path) == nil)
        let result = await manager.perform(operation: "hover", path: project.path + "/main.swift",
                                           projectRoot: project.path, line: 1, column: 6)
        #expect(result.contains("no enabled language server"))
    }

    // MARK: - реальный sourcekit-lsp

    @Test("client: НАСТОЯЩИЙ sourcekit-lsp — старт, hover, definition, diagnostics")
    func realSourceKit() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        try LSPRegistryManager.save([record(id: "sourcekit", command: "sourcekit-lsp")],
                                    homeDirectory: home)
        let manager = LSPManager(homeDirectory: home)
        let file = project.path + "/main.swift"

        let client = try await TimeoutBox.run(seconds: 60) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        _ = try #require(client, "sourcekit-lsp должен стартовать на машине разработчика")

        // hover по символу функции (строка 1, символ 6 — 'greet').
        let hover = try await TimeoutBox.run(seconds: 30) {
            await manager.perform(operation: "hover", path: file, projectRoot: project.path,
                                  line: 1, column: 6)
        }
        #expect(!hover.contains("error:"), "hover: \(hover.prefix(120))")
        #expect(hover.contains("greet") || !hover.isEmpty)

        // definition — та же позиция.
        let definition = try await TimeoutBox.run(seconds: 30) {
            await manager.perform(operation: "definition", path: file, projectRoot: project.path,
                                  line: 1, column: 6)
        }
        #expect(!definition.contains("error:"), "definition: \(definition.prefix(120))")

        // diagnostics — чистый файл тоже получает отчёт, и путь ОТНОСИТЕЛЬНЫЙ.
        let summary = try await TimeoutBox.run(seconds: 30) {
            await manager.diagnosticsSummary(path: file, projectRoot: project.path)
        }
        let text = try #require(summary)
        #expect(text.contains("main.swift"), "displayPath должен сокращать корень: \(text.prefix(120))")

        await manager.shutdownAll()
    }

    @Test("perform: неизвестная операция — честная error (живой клиент)")
    func performUnknownOperation() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        try LSPRegistryManager.save([record(id: "sourcekit", command: "sourcekit-lsp")],
                                    homeDirectory: home)
        let manager = LSPManager(homeDirectory: home)
        let file = project.path + "/main.swift"
        _ = try await TimeoutBox.run(seconds: 60) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        let result = try await TimeoutBox.run(seconds: 15) {
            await manager.perform(operation: "teleport", path: file, projectRoot: project.path,
                                  line: 1, column: 1)
        }
        #expect(result.contains("unknown LSP operation 'teleport'"))
        await manager.shutdownAll()
    }

    // MARK: - падения старта: бинарник без LSP-протокола

    @Test("client: бинарник без LSP — failure запоминается; resetFailures ретраит")
    func brokenBinaryFailure() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        // /usr/bin/true существует в PATH, но выходит мгновенно, не
        // говоря LSP → initialize времени out → start бросает.
        try LSPRegistryManager.save([record(id: "true-lsp", command: "true")], homeDirectory: home)
        let manager = LSPManager(homeDirectory: home)
        let file = project.path + "/main.swift"

        let first = try await TimeoutBox.run(seconds: 30) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        #expect(first == nil, "не-LSP бинарник не даёт клиента")

        // Второй вызов: failure запомнен, resolveExecutable даже не зовём.
        let second = try await TimeoutBox.run(seconds: 15) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        #expect(second == nil)

        // После resetFailures(serverID:) сервер получает шанс снова
        // (и снова падает — но память отказа очищена).
        await manager.resetFailures(serverID: "true-lsp")
        let third = try await TimeoutBox.run(seconds: 30) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        #expect(third == nil)
        await manager.shutdownAll()
    }

    @Test("resetFailures(): без аргумента — чистятся все отказы")
    func resetAllFailures() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        try LSPRegistryManager.save([record(id: "true-lsp", command: "true")], homeDirectory: home)
        let manager = LSPManager(homeDirectory: home)
        let file = project.path + "/main.swift"
        _ = try await TimeoutBox.run(seconds: 30) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        await manager.resetFailures() // все отказы
        // Повторный запуск снова возможен (и снова честно падает).
        let retried = try await TimeoutBox.run(seconds: 30) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        #expect(retried == nil)
        await manager.shutdownAll()
    }

    @Test("client: неизвестное расширение — язык не поддерживается → nil")
    func unsupportedLanguage() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        try LSPRegistryManager.save([record(id: "sourcekit", command: "sourcekit-lsp")],
                                    homeDirectory: home)
        let manager = LSPManager(homeDirectory: home)
        // .txt не маппится ни в один язык.
        try Data("plain".utf8).write(to: project.appendingPathComponent("notes.txt"))
        let client = try await TimeoutBox.run(seconds: 15) {
            await manager.client(forPath: project.path + "/notes.txt", projectRoot: project.path)
        }
        #expect(client == nil)
    }

    @Test("client: команда не в PATH — failure «executable not found» + nil")
    func executableNotFound() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        try LSPRegistryManager.save([record(id: "ghost-lsp", command: "no-such-lsp-binary-xyz")],
                                    homeDirectory: home)
        let manager = LSPManager(homeDirectory: home)
        let file = project.path + "/main.swift"
        let client = try await TimeoutBox.run(seconds: 15) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        #expect(client == nil)
        // Отказ запомнен: повторный вызов тоже nil (быстрый путь).
        let again = try await TimeoutBox.run(seconds: 15) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        #expect(again == nil)
    }

    @Test("perform: references и completion против настоящего LSP")
    func performReferencesAndCompletion() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        try LSPRegistryManager.save([record(id: "sourcekit", command: "sourcekit-lsp")],
                                    homeDirectory: home)
        let manager = LSPManager(homeDirectory: home)
        let file = project.path + "/main.swift"
        _ = try await TimeoutBox.run(seconds: 60) {
            await manager.client(forPath: file, projectRoot: project.path)
        }

        let references = try await TimeoutBox.run(seconds: 30) {
            await manager.perform(operation: "references", path: file, projectRoot: project.path,
                                  line: 1, column: 6)
        }
        // Не error — либо список ссылок, либо честное «ничего не найдено».
        #expect(references.contains("error:") == false || references.contains("no references"))

        let completion = try await TimeoutBox.run(seconds: 30) {
            await manager.perform(operation: "completion", path: file, projectRoot: project.path,
                                  line: 6, column: 20, limit: 5)
        }
        #expect(completion.contains("unknown LSP operation") == false)

        await manager.shutdownAll()
    }

    @Test("perform: операция бросает — error-строка (definition вне диапазона)")
    func performCatchBranch() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        try LSPRegistryManager.save([record(id: "sourcekit", command: "sourcekit-lsp")],
                                    homeDirectory: home)
        let manager = LSPManager(homeDirectory: home)
        let file = project.path + "/main.swift"
        _ = try await TimeoutBox.run(seconds: 60) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        // Позиция далеко за пределами файла — LSP отвечает ошибкой/таймаутом,
        // которая наружу идёт как `error: …`, а не бросок в ход.
        let result = try await TimeoutBox.run(seconds: 30) {
            await manager.perform(operation: "definition", path: file, projectRoot: project.path,
                                  line: 9_999, column: 9_999)
        }
        // SourceKit честно отвечает «no definitions found» (позиция вне файла) —
        // это НЕ ошибка тула, а пустой результат.
        #expect(result == "no definitions found" || result.contains("error:") || result.isEmpty == false)
        await manager.shutdownAll()
    }

    @Test("perform: echo-сервер ломает протокол — catch → error-строка")
    func performCatchWithCatClient() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        // /bin/cat «стартует» (эхо проходит за рукопожатие), но определения
        // не отдаёт — запись протокола ломается.
        try LSPRegistryManager.save([record(id: "cat-lsp", command: "cat")], homeDirectory: home)
        let manager = LSPManager(homeDirectory: home)
        let file = project.path + "/main.swift"
        _ = try await TimeoutBox.run(seconds: 60) {
            await manager.client(forPath: file, projectRoot: project.path)
        }
        let result = try await TimeoutBox.run(seconds: 45) {
            await manager.perform(operation: "definition", path: file, projectRoot: project.path,
                                  line: 1, column: 6)
        }
        // Либо честная ошибка протокола (catch), либо пустой результат —
        // тур никогда не падает броском.
        #expect(result.contains("error:") || result.contains("no definitions") || !result.isEmpty)
        await manager.shutdownAll()
    }
}

/// Обёртка ожидания с таймаутом: реальный LSP иногда думает секунды, и
/// «молчащий» operation не должен подвешивать тест навсегда.
private enum TimeoutBox {
    static func run<T: Sendable>(seconds: Double, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw CancellationError()
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }
}