import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Ответы OpenAI-совместимого API до разбора JSON клиентом, без сети.
private actor NestedAPIReplies: DirectChatTransport {
    private var replies: [(String, String)]
    private(set) var requests: [String] = []

    init(_ replies: [(String, String)]) { self.replies = replies }

    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        requests.append(String(decoding: body, as: UTF8.self))
        guard !replies.isEmpty else { return nil }
        let (text, reason) = replies.removeFirst()
        let choice: [String: Any] = ["message": ["role": "assistant", "content": text],
                                     "finish_reason": reason]
        do {
            return (200, try JSONSerialization.data(withJSONObject: ["choices": [choice]]))
        } catch {
            Issue.record(error)
            return nil
        }
    }

    func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
}

@Suite("Nested API turns preserve provider cutoffs")
struct NestedAPITurnCutTests {
    private let read = "```tool\n{\"name\":\"read_file\",\"args\":{\"path\":\"a.swift\"}}\n```"
    private let append = "```tool\n{\"name\":\"append_file\",\"args\":{\"path\":\"a.swift\",\"content\":\"unsafe\"}}\n```"

    @Test("A closed tool block cut by the API is retried, only the fresh call is executed")
    func roleCutAndRetry() async throws {
        let api = NestedAPIReplies([(read, "length"), (read, "stop"), ("ready", "stop")])
        let provider = CustomProvider(id: "nested-test", name: "Test", type: .openAI,
                                      baseURL: "https://nested.invalid/v1", apiKey: "")
        let context = RoleTransportContext(customProviders: [provider], localProviders: [],
                                           serverProviders: [], serverConnected: false,
                                           serverPort: 0, agentMode: .build)
        let executor = RoleRequestExecutor(context: context, directTransport: api)
        let loop = RoleToolLoop(role: .planning, allowedTools: ["read_file"])
        var executed: [String] = []
        let result = try await loop.run(baseInput: "read") { input in
            try await executor.send(role: .planning,
                                    assignment: ModelAssignment(providerID: provider.id, modelID: "model"),
                                    input: input)
        } execute: { call in
            executed.append(call.name)
            return "nested-read-result"
        }
        let requests = await api.requests
        try #require(requests.count == 3)
        #expect(!requests[1].contains("nested-read-result"))
        #expect(requests[2].contains("nested-read-result"))
        #expect(executed == ["read_file"])
        #expect(result.text == "ready")
        #expect(result.finishReason == "stop")
        #expect(result.rawResponses?.count == 3)
    }

    @Test("A nested text continuation keeps the prefix and removes overlap")
    func roleContinuesText() async throws {
        let loop = RoleToolLoop(role: .review, allowedTools: ["read_file"])
        var round = 0
        let result = try await loop.run(baseInput: "review") { input in
            round += 1
            if round == 1 { return ModelRoleResult(text: "first part", finishReason: "max_tokens") }
            #expect(input.contains(StreamContinuationLogic.continuationPrompt))
            return ModelRoleResult(text: "part done", finishReason: "stop")
        } execute: { _ in
            Issue.record("Plain text must never execute a tool")
            return ""
        }
        #expect(round == 2)
        #expect(result.text == "first part done")
    }

    @Test("A child must not approve, write or report success for repeated truncated append calls")
    func subagentCutAppend() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
        }
        let file = root.appendingPathComponent("a.swift")
        try "original".write(to: file, atomically: true, encoding: .utf8)
        let api = NestedAPIReplies([(append, "max_output_tokens"), (append, "length")])
        let url = try #require(URL(string: "https://nested.invalid/v1"))
        var context = SubagentRunner.Context(
            parentSessionID: UUID().uuidString, projectKey: ChatSession.standaloneProjectKey,
            directory: root.path, projectRoot: root.path,
            transport: .openAICompatible(baseURL: url, apiKey: "test", model: "model"),
            allowedTools: ["append_file"], approvalRequest: { _ in
                Issue.record("Truncated call reached approval")
                return true
            })
        context.directTransport = api
        let child = SubagentRunner.makeChild(description: "worker", prompt: "append", context: context)
        defer { _ = DatabaseBridge.shared.deleteSession(id: child.id) }
        let result = await SubagentRunner.runChild(child, description: "worker", prompt: "append", context: context)
        #expect(await api.requests.count == 2)
        #expect(result.failed)
        #expect(!result.text.contains("unsafe"))
        #expect(try String(contentsOf: file, encoding: .utf8) == "original")
        let stored = DatabaseBridge.shared.loadChildSessions(parentID: context.parentSessionID,
                                                             projectKey: context.projectKey)
        #expect(stored.first?.subagentStatus == SubagentRunner.statusFailed)
    }
}
