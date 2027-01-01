import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("2.2 · Завершение вложенных ходов")
struct NestedTurnCompletionTests {
    @Test("Роль без инструментов продолжает обрезанный ответ")
    func continuePlainRole() async throws {
        let loop = RoleToolLoop(role: .finalResponse, allowedTools: [])
        var rounds = 0
        let result = try await loop.run(baseInput: "summarize") { prompt in
            rounds += 1
            if rounds == 1 {
                #expect(prompt == "summarize")
                return ModelRoleResult(text: "first part", finishReason: "length")
            }
            #expect(prompt.contains(StreamContinuationLogic.continuationPrompt))
            return ModelRoleResult(text: "part done", finishReason: "stop")
        } execute: { _ in
            Issue.record("У роли нет инструментов")
            return ""
        }
        #expect(rounds == 2)
        #expect(result.text == "first part done")
        #expect(result.finishReason == "stop")
    }

    @Test("Роль может объяснить сетевую ошибку обычным текстом")
    func errorTermsInAnswer() async throws {
        let loop = RoleToolLoop(role: .finalResponse, allowedTools: [])
        let answer = "The HTTP 429 rate limit applies to the whole account."
        let result = try await loop.run(baseInput: "Explain 429") { _ in
            ModelRoleResult(text: answer, finishReason: "stop")
        } execute: { _ in
            Issue.record("У роли нет инструментов")
            return ""
        }
        #expect(result.text == answer)
    }

    /// Все ответы до последнего запрашивают чтение. На границе бюджета
    /// различаем настоящий ответ и просьбу о ещё одном вызове.
    private actor RepeatingReader: DirectChatTransport {
        let givesAnswer: Bool
        private(set) var requests = 0

        init(givesAnswer: Bool) { self.givesAnswer = givesAnswer }

        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            requests += 1
            let read = "```tool\n{\"name\":\"list_dir\",\"args\":{\"path\":\"probe-\(requests)\"}}\n```"
            let text = givesAnswer && requests == SubagentRunner.maxToolIterations ? "ready" : read
            let choice: [String: Any] = ["message": ["role": "assistant", "content": text],
                                         "finish_reason": "stop"]
            do {
                return (200, try JSONSerialization.data(withJSONObject: ["choices": [choice]]))
            } catch {
                Issue.record(error)
                return nil
            }
        }

        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    }

    @Test("Последняя итерация подагента успешна только при готовом ответе", arguments: [false, true])
    func lastChildRound(givesAnswer: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for index in 1...SubagentRunner.maxToolIterations {
            try FileManager.default.createDirectory(at: root.appendingPathComponent("probe-\(index)"), withIntermediateDirectories: true)
        }
        defer {
            do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
        }
        let api = RepeatingReader(givesAnswer: givesAnswer)
        let url = try #require(URL(string: "https://nested.invalid/v1"))
        var context = SubagentRunner.Context(
            parentSessionID: UUID().uuidString, projectKey: ChatSession.standaloneProjectKey,
            directory: root.path, projectRoot: root.path,
            transport: .openAICompatible(baseURL: url, apiKey: "test", model: "model"),
            allowedTools: ["list_dir"])
        context.directTransport = api
        let child = SubagentRunner.makeChild(description: "worker", prompt: "inspect", context: context)
        defer { _ = DatabaseBridge.shared.deleteSession(id: child.id) }
        let result = await SubagentRunner.runChild(child, description: "worker", prompt: "inspect", context: context)
        #expect(await api.requests == SubagentRunner.maxToolIterations)
        #expect(result.failed == !givesAnswer)
        #expect(!result.text.contains("list_dir"))
        if givesAnswer { #expect(result.text == "ready") }
        let stored = DatabaseBridge.shared.loadChildSessions(parentID: context.parentSessionID,
                                                             projectKey: context.projectKey)
        let expected = givesAnswer ? SubagentRunner.statusDone : SubagentRunner.statusFailed
        #expect(stored.first?.subagentStatus == expected)
    }
}
