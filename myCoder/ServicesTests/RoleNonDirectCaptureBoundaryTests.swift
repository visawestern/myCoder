import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Intercepts every request in the injected URLSession, including wrong URLs.
/// The only successful responses are synthetic, explicitly registered routes.
private final class NonDirectFixtureWire: URLProtocol {
    struct Receipt: Sendable {
        let method: String
        let url: String
        let authorization: String?
        let body: Data
    }

    private struct Script: Sendable {
        let responses: [String: Data]
        var receipts: [Receipt] = []
    }

    private static let scripts = SendableBox<[String: Script]>([:])

    static func register(_ host: String, _ responses: [String: Data]) {
        scripts.mutate { $0[host] = Script(responses: responses) }
    }

    static func receipts(_ host: String) -> [Receipt] { scripts.value[host]?.receipts ?? [] }

    static func finish(_ host: String) {
        scripts.mutate { _ = $0.removeValue(forKey: host) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host, let body = Self.bytes(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let method = request.httpMethod ?? ""
        let receipt = Receipt(method: method, url: url.absoluteString,
            authorization: request.value(forHTTPHeaderField: "Authorization"), body: body)
        let reply = Self.scripts.update { scripts -> Data? in
            guard var script = scripts[host] else { return nil }
            script.receipts.append(receipt)
            scripts[host] = script
            guard method == "POST", url.scheme == "http", url.port == 8765,
                  url.query == nil, url.fragment == nil else { return nil }
            return script.responses[url.path]
        }
        guard let reply, let response = HTTPURLResponse(url: url, statusCode: 200,
            httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func bytes(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { buffer.deallocate() }
        while true {
            let count = stream.read(buffer, maxLength: 4096)
            if count < 0 { return nil }
            if count == 0 { return data }
            data.append(buffer, count: count)
            if data.count > 1_048_576 { return nil }
        }
    }
}

private struct NonDirectFixtureNoFallback: DirectChatTransport {
    let calls: SendableBox<Int>
    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        calls.mutate { $0 += 1 }
        return nil
    }
    func get(url: String, headers: [String: String]) async -> (Int, Data)? {
        calls.mutate { $0 += 1 }
        return nil
    }
}

@MainActor
@Suite("G-A3.07 original non-direct role boundary")
struct RoleNonDirectCaptureBoundaryTests {
    private enum Route: String, CaseIterable, Sendable { case acp, mimo }

    private struct Factories: Sendable {
        var acpURLs: [String] = []
        var acpKeys: [String] = []
        var mimo = 0
    }

    private struct Fixture {
        let host: String
        let context: RoleTransportContext
        let config: ModelRoutingConfiguration
        let primary: ModelAssignment
        let selected: ModelAssignment
        let executor: RoleRequestExecutor
        let session: URLSession
        let factories: SendableBox<Factories>
        let fallback: SendableBox<Int>
        let diagnostics: SendableBox<[String]>
        let diagnosticEnabled: Bool
    }

    private let key = "fixture-only-acp-key"
    private let prompt = "Read-only discussion; explain the existing behavior without edits."

    /// The primary is an unrelated, usable direct model. Only the specified
    /// non-direct role may invoke its injected synthetic HTTP client.
    private func makeFixture(_ route: Route, responseText: String, diagnosticEnabled: Bool = true) throws -> Fixture {
        let host = UUID().uuidString.lowercased() + ".role.invalid"
        let endpoint = "http://\(host):8765/v1"
        let endpointURL = try #require(URL(string: endpoint))
        let acpID = "original-acp-" + host
        let mimoID = "original-mimo-" + host
        let acp = CustomProvider(id: acpID, name: "Synthetic ACP", type: .acp,
            baseURL: endpoint, apiKey: "", isEnabled: true, acpEnabled: true, requiresAPIKey: false)
        let mimo = MimoProviderResponse(id: mimoID, name: "Synthetic MiMo", models: [:])
        let direct = LocalProviderConfig(id: "foreign-direct-" + host, kind: .strata,
            host: "127.0.0.1", port: 1, models: ["foreign-model"])
        let selected = ModelAssignment(providerID: route == .acp ? acpID : mimoID,
            modelID: "original-\(route.rawValue)-model")
        let primary = ModelAssignment(providerID: direct.id, modelID: direct.models[0])
        let config = ModelRoutingConfiguration(mode: .perRole,
            assignments: [.planning: selected], rolesUseTools: false)
        let syntheticKey = key
        let defaults = TestDefaults("non-direct-role-boundary")
        let diagnostics = SendableBox<[String]>([])
        let context = RoleTransportContext(customProviders: [acp], localProviders: [direct],
            serverProviders: [mimo], serverConnected: true, serverPort: 8765, agentMode: .plan,
            requestDomain: .init(defaults: defaults,
                credentialLookup: { $0.id == acpID ? syntheticKey : nil },
                diagnostics: .init(isEnabled: { diagnosticEnabled }, log: { line in diagnostics.mutate { $0.append(line) } })))
        let fallback = SendableBox(0)
        let factories = SendableBox(Factories())
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [NonDirectFixtureWire.self]
        let session = URLSession(configuration: sessionConfig)
        let acpBody: [String: Any] = ["id": "fixture", "object": "chat.completion", "created": 1,
            "model": selected.modelID, "choices": [[
                "index": 0, "message": ["role": "assistant", "content": responseText], "finish_reason": "stop"
            ]]]
        let mimoBody: [[String: Any]] = [["info": ["role": "assistant", "id": "fixture-message"],
            "parts": [["type": "text", "text": responseText]]]]
        if route == .acp {
            NonDirectFixtureWire.register(host, [
                "/v1/chat/completions": try JSONSerialization.data(withJSONObject: acpBody)
            ])
        } else {
            NonDirectFixtureWire.register(host, [
                "/session": Data(#"{"id":"fixture-ephemeral","slug":"","projectID":"","directory":"","title":"fixture","version":"1.0","time":{"created":1,"updated":1}}"#.utf8),
                "/session/fixture-ephemeral/message": try JSONSerialization.data(withJSONObject: mimoBody)
            ])
        }
        var executor = RoleRequestExecutor(context: context, directTransport: NonDirectFixtureNoFallback(calls: fallback))
        executor.acpClientFactory = { url, key in
            factories.mutate { $0.acpURLs.append(url); $0.acpKeys.append(key) }
            // Always return the fake-owned client, never production fallback.
            return ACPClient(baseURL: endpointURL, apiKey: syntheticKey, session: session)
        }
        executor.mimoClientFactory = {
            factories.mutate { $0.mimo += 1 }
            return MimoServeClient(host: host, port: 8765, session: session)
        }
        return Fixture(host: host, context: context, config: config, primary: primary,
            selected: selected, executor: executor, session: session, factories: factories, fallback: fallback,
            diagnostics: diagnostics, diagnosticEnabled: diagnosticEnabled)
    }

    private func finish(_ fixture: Fixture) {
        fixture.session.invalidateAndCancel()
        NonDirectFixtureWire.finish(fixture.host)
    }

    private func guidance() throws -> RoutedRolePromptGuidance {
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .plan,
            taskOwner: .init(sceneID: UUID(), sceneVisit: UUID(), feedVisit: UUID(), databaseVisit: UUID(),
                sessionID: Data("synthetic-owner".utf8), projectRoot: nil, taskID: UUID()))
        return try #require(RoutedRolePromptGuidance(originalHumanPrompt: prompt, plan: plan))
    }

    @Test("Guided ACP/MiMo assignment cannot borrow direct primary or reach a physical client",
          arguments: Route.allCases)
    private func guidedDenial(_ route: Route) async throws {
        let fixture = try makeFixture(route, responseText: "must not dispatch")
        defer { finish(fixture) }
        let routes = CapturedRoutedWriterRoutes(configuration: fixture.config,
            primary: fixture.primary, context: fixture.context)
        let resolved = ModelRouteResolver(configuration: fixture.config, primary: fixture.primary)
        #expect(resolved.assignment(for: .planning) == fixture.selected)
        #expect(routes.directRoleTarget(for: .planning) == nil)
        let foreign = try #require(routes.directRoleTarget(for: .finalResponse))
        #expect(foreign.providerID == fixture.primary.providerID)
        let authorizations = SendableBox(0)
        let fence = RoutedGuidancePhysicalFence(routes: routes, current: { _ in
            authorizations.mutate { $0 += 1 }
            return true
        })
        do {
            _ = try fence.admission(role: .planning, assignment: fixture.selected, context: fixture.context)
            Issue.record("Unsupported guided non-direct role admitted")
        } catch {
            #expect(error is DirectRouteInvalidated)
        }
        let guide = try guidance()
        let input = TurnRoutePrompts.input(role: .planning, request: prompt, artifacts: [:], guidance: guide)
        let attempted: DirectRequestDispatch.Authorization = { authorizations.mutate { $0 += 1 } }
        for target in [nil as RotationTarget?, foreign] {
            do {
                _ = try await fixture.executor.send(role: .planning, assignment: fixture.selected,
                    input: input, capturedDirectTarget: target,
                    authorizeDispatch: target == nil ? nil : attempted, roleGuidance: guide)
                Issue.record("Unsupported guided adapter returned a completion")
            } catch {
                #expect(error is DirectRouteInvalidated)
            }
        }
        #expect(authorizations.value == 0)
        #expect(fixture.factories.value.acpURLs.isEmpty && fixture.factories.value.mimo == 0)
        #expect(NonDirectFixtureWire.receipts(fixture.host).isEmpty && fixture.fallback.value == 0)
        #expect(fixture.diagnostics.value.isEmpty)
    }

    @Test("Legacy unguided text-only role sends exactly its own ACP or ephemeral MiMo request",
          arguments: Route.allCases)
    private func unguidedOwnRole(_ route: Route) async throws {
        let fixture = try makeFixture(route, responseText: "fixture original role answer")
        defer { finish(fixture) }
        let executions = SendableBox(0)
        let result = try await RoleToolLoop(role: .planning, allowedTools: []).run(baseInput: prompt,
            send: { text in try await fixture.executor.send(role: .planning, assignment: fixture.selected, input: text) },
            execute: { _ in executions.mutate { $0 += 1 }; return "unexpected" })
        #expect(result.text == "fixture original role answer")
        #expect(executions.value == 0 && fixture.fallback.value == 0)
        try verifyWire(route, fixture)
    }

    @Test("Unguided no-tool non-direct role cannot execute an unadvertised model-produced tool",
          arguments: Route.allCases)
    private func noToolGrant(_ route: Route) async throws {
        let fence = String(repeating: "\u{0060}", count: 3)
        let response = fence + "tool\n" + #"{"name":"read_file","args":{"path":"never-read-fixture.txt"}}"# + "\n" + fence
        let fixture = try makeFixture(route, responseText: response, diagnosticEnabled: false)
        defer { finish(fixture) }
        let executions = SendableBox(0)
        do {
            _ = try await RoleToolLoop(role: .planning, allowedTools: []).run(baseInput: prompt,
                send: { text in try await fixture.executor.send(role: .planning, assignment: fixture.selected, input: text) },
                execute: { _ in executions.mutate { $0 += 1 }; return "unexpected" })
            Issue.record("Unadvertised tool attempt became a successful answer")
        } catch {
            #expect(!(error is CancellationError))
        }
        #expect(executions.value == 0 && fixture.fallback.value == 0)
        try verifyWire(route, fixture)
    }

    private func verifyWire(_ route: Route, _ fixture: Fixture) throws {
        let wire = NonDirectFixtureWire.receipts(fixture.host)
        let factories = fixture.factories.value
        let base = "http://\(fixture.host):8765"
        #expect(wire.allSatisfy { $0.method == "POST" })
        if route == .mimo && fixture.diagnosticEnabled {
            let send = try #require(wire.last)
            #expect(fixture.diagnostics.value == ["[MiMo REQ] POST bodyBytes=\(send.body.count)"])
        } else {
            #expect(fixture.diagnostics.value.isEmpty)
        }
        if route == .acp {
            try #require(wire.count == 1)
            #expect(factories.acpURLs == [base + "/v1"] && factories.acpKeys == [key])
            #expect(factories.mimo == 0)
            #expect(wire[0].url == base + "/v1/chat/completions" && wire[0].authorization == "Bearer " + key)
            let json = try #require(try JSONSerialization.jsonObject(with: wire[0].body) as? [String: Any])
            #expect(json["model"] as? String == fixture.selected.modelID)
            #expect(json["agent"] as? String == "plan" && json["stream"] as? Bool == false)
            #expect(json["tools"] == nil && json["tool_choice"] == nil)
            let messages = try #require(json["messages"] as? [[String: Any]])
            try #require(messages.count == 1)
            #expect(messages[0]["role"] as? String == "user" && messages[0]["content"] as? String == prompt)
        } else {
            try #require(wire.count == 2)
            #expect(factories.mimo == 1 && factories.acpURLs.isEmpty)
            #expect(wire.map(\.url) == [base + "/session", base + "/session/fixture-ephemeral/message"])
            #expect(wire.allSatisfy { $0.authorization == nil })
            let create = try #require(try JSONSerialization.jsonObject(with: wire[0].body) as? [String: Any])
            #expect(create["title"] as? String == String(prompt.prefix(60)))
            let send = try #require(try JSONSerialization.jsonObject(with: wire[1].body) as? [String: Any])
            let model = try #require(send["model"] as? [String: String])
            #expect(model["providerID"] == fixture.selected.providerID && model["modelID"] == fixture.selected.modelID)
            #expect(send["agent"] as? String == "plan" && send["permission"] == nil && send["tools"] == nil)
            let parts = try #require(send["parts"] as? [[String: Any]])
            try #require(parts.count == 1)
            #expect(parts[0]["type"] as? String == "text" && parts[0]["text"] as? String == prompt)
        }
    }
}
