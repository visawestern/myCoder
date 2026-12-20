import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI

/// Покрытие `MyCoderAPIServer+Context` (POST /api/context-preview): guard'ы
/// (app state, message), путь с projectPath из тела и из выбранного workspace,
/// web-роут (systemPrompt конфига попадает в системную инструкцию) и
/// переопределение modelId для расчёта окна контекста.
///
/// Часть общего suite браузерного API: сериализация + общий харнес
/// (withAppState/withoutAppState, seeding хранилища).
@MainActor
extension MyCoderAPIServerBrowserAPITests {

    private var contextAPIServer: MyCoderAPIServer { MyCoderAPIServer.shared }

    private func json(_ response: String) -> [String: Any] {
        BrowserAPIHarness.json(response)
    }

    private func errorText(_ response: String) -> String {
        json(response)["error"] as? String ?? ""
    }

    private func contextBody(_ dict: [String: Any]) -> String {
        String(data: (try? JSONSerialization.data(withJSONObject: dict)) ?? Data(),
               encoding: .utf8) ?? ""
    }

    /// Временный проект с РЕАЛЬНЫМ снапшотом индекса: `ProjectFileIndexStore`
    /// — не индексатор, а читатель `.mimo/file_index.json` (проверено 2026-11-18:
    /// без снапшота load() честно отдаёт [], и indexedFiles == 0 by-design).
    /// Фиксированный путь: каждый новый UUID открывал новый namespace в
    /// глобальной тестовой БД, и за дни чанковых прогонов файл раздулся до
    /// 535 МБ (open+createSchema = ~46 с на тест). Владелец разрешил чистку
    /// 2026-11-18; фиксированный путь держит БД ровно одним namespace'ом.
    private func tempProject() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-ctx-fixed", isDirectory: true)
        // Удаление может упасть «нет такого файла» (код 4) при первом запуске —
// это норма: путь переиспользуется между тестами фиксированно.
try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("App.swift")
        try "func greet() -> String { \"hi\" }\n"
            .write(to: file, atomically: true, encoding: .utf8)
        ProjectFileIndexStore.save(projectPath: root.path, records: [
            FileIndexRecord(path: "App.swift", hash: "h1", size: 30,
                            lastModified: 0, language: "swift",
                            searchableText: "func greet() -> String { \"hi\" }")
        ])
        return root
    }

    // MARK: - guards

    @Test("contextPreview: без AppState — app not ready")
    func contextPreviewNeedsAppState() async throws {
        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await contextAPIServer.handleContextPreview(body: contextBody(["message": "hi"]))
        }) == "app not ready")
    }

    @Test("contextPreview: message required (пусто/пробелы/битое тело)")
    func contextPreviewMessageRequired() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await contextAPIServer.handleContextPreview(body: "{}")
        }) == "message is required")
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await contextAPIServer.handleContextPreview(body: contextBody(["message": "   \n\t "]))
        }) == "message is required")
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await contextAPIServer.handleContextPreview(body: "not-json")
        }) == "message is required")
    }

    // MARK: - полный путь

    @Test("contextPreview: полный путь — contextWindow и selectedModel в ответе")
    func contextPreviewHappyPath() async throws {
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        // Изолированное состояние: выключаем planner и point-context — иначе
        // конвейер строит борд и считает импакт (98с на временном проекте).
        let state = BrowserAPIHarness.makeAppState()
        state.isLocalQueryPlannerEnabled = false
        state.isPointContextEnabled = false
        __myCoderAppState = state
        let payload = json(await contextAPIServer.handleContextPreview(
            body: contextBody(["message": "перейди на App.swift", "projectPath": project.path]))
        )
        #expect(payload["error"] == nil)
        #expect(payload["contextWindow"] is Int)
        #expect(payload["selectedModel"] is String)
        // Переданный projectPath действительно используется сбором.
        #expect((payload["projectPath"] as? String ?? "").contains("mycoder-ctx-"))
        #expect(payload["message"] as? String == "перейди на App.swift")
        // Файл проекта попал в индекс (сбор реальный, не заглушка).
        #expect((payload["indexedFiles"] as? Int ?? 0) >= 1)
        #expect(payload["status"] != nil)
        #expect(payload["stages"] != nil)
    }

    @Test("contextPreview: пустой projectPath — сбор без файлов (пустой корень)")
    func contextPreviewNoProject() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        let state = BrowserAPIHarness.makeAppState()
        state.isLocalQueryPlannerEnabled = false
        state.isPointContextEnabled = false
        __myCoderAppState = state
        let payload = json(await contextAPIServer.handleContextPreview(
            body: contextBody(["message": "hi"]))
        )
        #expect(payload["error"] == nil)
        #expect(payload["contextWindow"] is Int)
    }

    @Test("contextPreview: modelId из тела переопределяет модель окна")
    func contextPreviewModelOverride() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        let payload = json(await BrowserAPIHarness.withAppState {
            await contextAPIServer.handleContextPreview(
                body: contextBody(["message": "hi", "modelId": "gpt-4o-mini"]))
        })
        #expect(payload["selectedModel"] as? String == "gpt-4o-mini")
        #expect(payload["contextWindow"] as? Int == ContextWindowCatalog.limit(for: "gpt-4o-mini"))
    }

    @Test("contextPreview: пустой projectPath берётся из выбранного workspace")
    func contextPreviewWorkspaceFallback() async throws {
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        let state = BrowserAPIHarness.makeAppState()
        state.isLocalQueryPlannerEnabled = false
        state.isPointContextEnabled = false
        state.selectedWorkspace = Workspace(name: "ctx-test", path: project.path)
        __myCoderAppState = state
        let payload = json(await contextAPIServer.handleContextPreview(
            body: contextBody(["message": "hi"]))
        )
        #expect((payload["projectPath"] as? String ?? "").contains("mycoder-ctx-"))
    }

    @Test("Context preview never includes an archived web account's system rules")
    func archivedAccountRulesAreNotActive() async throws {
        let state = BrowserAPIHarness.makeAppState()
        state.isLocalQueryPlannerEnabled = false
        state.isPointContextEnabled = false
        state.selectedProviderID = "web:archived"
        let server = MyCoderAPIServer()
        server.appStateProvider = { state }
        let request = contextBody(["message": "hi", "modelId": "gpt-4o-mini"])
        let initial = json(await server.handleContextPreview(body: request))
        WebProviderStore.save([WebProviderConfig(id: "archived", vendor: .kimi,
            systemPrompt: String(repeating: "ARCHIVED_ONLY", count: 80))], defaults: state.defaults)
        let after = json(await server.handleContextPreview(body: request))
        let originalBytes = try #require(initial["systemPromptBytes"] as? Int)
        #expect(originalBytes > 0)
        #expect(after["systemPromptBytes"] as? Int == originalBytes)
        #expect(after["selectedModel"] as? String == "gpt-4o-mini")
        #expect(after["contextWindow"] as? Int == ContextWindowCatalog.limit(for: "gpt-4o-mini"))
    }

    @Test("Превью Direct использует каталог MCP и не расходует кнопку всех инструментов")
    func contextPreviewDirectTools() async throws {
        let state = BrowserAPIHarness.makeAppState()
        state.isLocalQueryPlannerEnabled = false
        state.isPointContextEnabled = false
        state.agentMode = .build
        state.customProviders = [
            CustomProvider(id: "preview", name: "Preview", type: .openAI,
                           baseURL: "http://localhost/v1", isEnabled: true, models: ["preview-model"])
        ]
        state.selectedProviderID = "preview"
        state.selectedModel = "preview-model"
        let server = MyCoderAPIServer()
        server.appStateProvider = { state }
        let item = MCPToolDescriptor(serverID: "demo", name: "lookup", description: "Lookup",
                                     inputSchemaJSON: #"{"type":"object","properties":{}}"#)
        let request = contextBody(["message": "Объясни текущую структуру проекта"])
        for all in [false, true, true, false] {
            state.forceAllToolsForTurn = all
            let payload = json(await server.handleContextPreview(body: request) { route in
                guard case .openAICompatible = route else {
                    Issue.record("Expected Direct route")
                    return ([], [])
                }
                return ([item], [])
            })
            let prompt = try #require(payload["auditText"] as? String)
            #expect(prompt.contains(item.qualifiedName))
            let tools = try #require(prompt.split(separator: "\n").first {
                $0.contains("Tools in this turn's contract (")
            })
            #expect(tools.contains("git_commit") == all)
            #expect(state.forceAllToolsForTurn == all)
        }
    }
}
