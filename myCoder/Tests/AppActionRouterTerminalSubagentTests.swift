import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Прямые API-действия терминала и субагента: процесс запускается через
/// шов раннера, субагент — через шов запуска; сеть и настоящий шелл в тестах
/// не нужны, проверяются именно роутинг, параметры и формы ответов.
@MainActor
@Suite("AppActionRouter — terminal.run and subagent.spawn")
struct AppActionRouterTerminalSubagentTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(
            suiteName: "term-sub-\(UUID().uuidString)")!)
    }

    @Test("terminal.run: команда и таймаут уходят в раннер, вывод возвращается")
    func terminalRunDelegatesToRunner() async throws {
        let state = makeState()
        var seenCommand: String?
        var seenTimeout: TimeInterval?
        let original = TerminalActionRuntime.run
        TerminalActionRuntime.run = { command, _, timeout in
            seenCommand = command
            seenTimeout = timeout
            return ProjectShellResult(output: "hello", exitCode: 0)
        }
        defer { TerminalActionRuntime.run = original }

        let result = try await AppActionRouter.shared.perform(
            action: "terminal.run",
            params: ["command": "echo hello", "timeout": 7],
            appState: state)
        #expect(result["output"] as? String == "hello")
        #expect(result["exitCode"] as? Int == 0)
        #expect(seenCommand == "echo hello")
        #expect(seenTimeout == 7)
    }

    @Test("terminal.run без команды отклоняется")
    func terminalRunRequiresCommand() async {
        let state = makeState()
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "terminal.run", params: [:], appState: state)
            Issue.record("без command действие должно падать")
        } catch {
            #expect(error.localizedDescription.contains("command"))
        }
    }

    @Test("subagent.spawn wait=true: создаёт дочерний чат и возвращает текст")
    func subagentSpawnWaitsAndReturnsText() async throws {
        let state = makeState()
        // Транспорт субагента требует прямого OpenAI-совместимого маршрута:
        // без провайдера route == .none и действие честно отказывается.
        state.customProviders = [
            CustomProvider(id: "custom", name: "Custom", type: .openAI,
                           baseURL: "https://api.example.com", isEnabled: true, models: ["m1"])
        ]
        state.selectedProviderID = "custom"
        state.selectedModel = "m1"
        let original = SubagentActionRuntime.runChild
        SubagentActionRuntime.runChild = { _, _, _, _ in ("subagent done", false) }
        defer { SubagentActionRuntime.runChild = original }

        let result = try await AppActionRouter.shared.perform(
            action: "subagent.spawn",
            params: ["prompt": "Проверь модуль", "description": "Проверка", "wait": true],
            appState: state)
        #expect((result["sessionId"] as? String)?.isEmpty == false)
        #expect(result["text"] as? String == "subagent done")
        #expect(result["status"] as? String == "done")
    }

    @Test("subagent.spawn без prompt отклоняется")
    func subagentSpawnRequiresPrompt() async {
        let state = makeState()
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "subagent.spawn", params: [:], appState: state)
            Issue.record("без prompt действие должно падать")
        } catch {
            #expect(error.localizedDescription.contains("prompt"))
        }
    }

    @Test("каталог содержит terminal.run и subagent.spawn")
    func catalogCoversTerminalAndSubagent() {
        let names = Set(AppActionRouter.catalog.compactMap { $0["name"] as? String })
        #expect(names.contains("terminal.run"))
        #expect(names.contains("subagent.spawn"))
    }
}
