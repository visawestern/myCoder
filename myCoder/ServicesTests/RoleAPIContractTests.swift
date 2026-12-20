import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Same app-owned role loop, over the actual non-streaming clients. Only the
/// HTTP boundary and the read-only tool are synthetic; no model is contacted.
@MainActor
@Suite("2.2 · Common role transport contract")
struct RoleAPIContractTests {
    private enum Route: String, CaseIterable, Sendable {
        case openAI, mimo, acp

        var requestsPerRound: Int { self == .mimo ? 2 : 1 }

        func providerID(host: String) -> String { "contract-\(rawValue)-\(host)" }
    }

    private typealias Provider = DirectChatStreamerSilenceTests.ScriptedSSEProtocol
    private typealias Step = DirectChatStreamerSilenceTests.Step
    private let fixture = DirectChatStreamerSilenceTests()
    private let readCall = "```tool\n{\"name\":\"read_file\",\"args\":{\"path\":\"fixture.txt\"}}\n```"
    private let toolResult = "ROLE-TOOL-RESULT-SENT-TO-SAME-MODEL"

    private func roleExecutor(host: String, session: URLSession) -> RoleRequestExecutor {
        let custom = [
            CustomProvider(id: Route.openAI.providerID(host: host), name: "fixture", type: .openAI,
                           baseURL: "http://\(host):8765/v1", apiKey: "", requiresAPIKey: false),
            CustomProvider(id: Route.acp.providerID(host: host), name: "fixture", type: .acp,
                           baseURL: "http://\(host):8765/v1", apiKey: "", acpEnabled: true, requiresAPIKey: false)
        ]
        let catalog = RoleTransportContext(
            customProviders: custom, localProviders: [],
            serverProviders: [MimoProviderResponse(id: Route.mimo.providerID(host: host), name: "fixture", models: [:])],
            serverConnected: true, serverPort: 8765, agentMode: .build)
        var executor = RoleRequestExecutor(
            context: catalog, directTransport: URLSessionDirectChatTransport(session: session))
        executor.mimoClientFactory = { MimoServeClient(host: host, port: 8765, session: session) }
        executor.acpClientFactory = { url, key in
            guard let url = URL(string: url) else { return nil }
            return ACPClient(baseURL: url, apiKey: key, session: session)
        }
        return executor
    }

    private func replies(_ route: Route, text: String, reason: String, index: Int) throws -> [[Step]] {
        if route == .mimo {
            let session = #"{"id":"synthetic-\#(index)","slug":"","projectID":"","directory":"","title":"fixture"}"#
            let response: [String: Any] = [
                "info": ["role": "assistant"], "parts": [["type": "text", "text": text]]
            ]
            return [[.send(session)], [.sendBytes(try JSONSerialization.data(withJSONObject: response))]]
        }
        let response: [String: Any] = [
            "id": "fixture", "object": "chat.completion", "created": 1, "model": "same-model",
            "choices": [["index": 0, "message": ["role": "assistant", "content": text], "finish_reason": reason]]
        ]
        return [[.sendBytes(try JSONSerialization.data(withJSONObject: response))]]
    }

    private func run(_ executor: RoleRequestExecutor, route: Route, host: String,
                     execute: @escaping RoleToolLoop.Execute) async throws -> ModelRoleResult {
        let loop = RoleToolLoop(role: .planning, allowedTools: ["read_file"])
        return try await loop.run(baseInput: "read only the fixture") { input in
            try await executor.send(
                role: .planning, assignment: ModelAssignment(providerID: route.providerID(host: host), modelID: "same-model"),
                input: input)
        } execute: { call in
            await execute(call)
        }
    }

    @Test("Every role adapter runs the allowed tool once and sends its result back",
          arguments: Route.allCases)
    private func toolAndCompletion(_ route: Route) async throws {
        let host = fixture.uniqueHost()
        let session = fixture.session()
        defer {
            Provider.finish(host: host)
            session.finishTasksAndInvalidate()
        }
        Provider.register(host: host, responses:
            try replies(route, text: readCall, reason: "stop", index: 1)
                + replies(route, text: "ready", reason: "stop", index: 2))
        var calls: [WebToolCall] = []
        let result = try await run(roleExecutor(host: host, session: session), route: route, host: host) { call in
            calls.append(call)
            return toolResult
        }
        try #require(calls.count == 1)
        #expect(calls[0].name == "read_file")
        #expect(calls[0].arguments["path"] == "fixture.txt")
        #expect(result.text == "ready")
        #expect(Provider.requestCount(host: host) == route.requestsPerRound * 2)
        let body = try #require(Provider.body(host: host, at: route.requestsPerRound * 2 - 1))
        #expect(body.contains("same-model"))
        #expect(body.contains(toolResult))
    }

    @Test("An interrupted following request fails without replaying the role tool",
          arguments: Route.allCases)
    private func connectionFailure(_ route: Route) async throws {
        let host = fixture.uniqueHost()
        let session = fixture.session()
        defer {
            Provider.finish(host: host)
            session.finishTasksAndInvalidate()
        }
        var scripted = try replies(route, text: readCall, reason: "stop", index: 1)
        if route == .mimo {
            scripted += try replies(route, text: "", reason: "stop", index: 2).dropLast()
        }
        scripted.append([.fail(.networkConnectionLost)])
        Provider.register(host: host, responses: scripted)

        var count = 0
        do {
            _ = try await run(roleExecutor(host: host, session: session), route: route, host: host) { _ in
                count += 1
                return toolResult
            }
            Issue.record("A dropped response must not produce a successful role answer")
        } catch {
            #expect(!(error is CancellationError))
        }
        #expect(count == 1)
        #expect(Provider.requestCount(host: host) == route.requestsPerRound * 2)
    }

    @Test("An already cancelled role never starts a provider request",
          arguments: Route.allCases)
    private func cancelBeforeDispatch(_ route: Route) async throws {
        let host = fixture.uniqueHost()
        let session = fixture.session()
        defer {
            Provider.finish(host: host)
            session.finishTasksAndInvalidate()
        }
        Provider.register(host: host, responses: try replies(route, text: "unused", reason: "stop", index: 1))
        let executor = roleExecutor(host: host, session: session)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await executor.send(
                role: .planning, assignment: ModelAssignment(providerID: route.providerID(host: host), modelID: "same-model"),
                input: "must not dispatch")
        }
        do {
            _ = try await task.value
            Issue.record("A cancelled role returned a successful answer")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(Provider.requestCount(host: host) == 0)
    }

    @Test("An OpenAI or ACP cutoff never executes the tool in that answer",
          arguments: [Route.openAI, .acp])
    private func cutTool(_ route: Route) async throws {
        let host = fixture.uniqueHost()
        let session = fixture.session()
        defer {
            Provider.finish(host: host)
            session.finishTasksAndInvalidate()
        }
        Provider.register(host: host, responses:
            try replies(route, text: readCall, reason: "length", index: 1)
                + replies(route, text: readCall, reason: "stop", index: 2)
                + replies(route, text: "ready", reason: "stop", index: 3))
        var calls: [WebToolCall] = []
        let result = try await run(roleExecutor(host: host, session: session), route: route, host: host) { call in
            calls.append(call)
            return toolResult
        }
        #expect(result.text == "ready")
        #expect(result.finishReason == "stop")
        #expect(calls.count == 1)
        #expect(Provider.requestCount(host: host) == 3)
        let repair = try #require(Provider.body(host: host, at: 1))
        let afterTool = try #require(Provider.body(host: host, at: 2))
        #expect(!repair.contains(toolResult))
        #expect(afterTool.contains(toolResult))
    }
}
