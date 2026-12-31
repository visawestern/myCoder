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

    struct Hold: Sendable {
        let path: String
        let failAfterRelease: Bool
        let entered = SendableBox(false)
        let release = SendableBox(false)
        let expired = SendableBox(false)

        init(path: String, failAfterRelease: Bool = false) {
            self.path = path
            self.failAfterRelease = failAfterRelease
        }
    }

    private struct Script: Sendable {
        var responses: [String: [Data]]
        let hold: Hold?
        var receipts: [Receipt] = []
    }

    private static let scripts = SendableBox<[String: Script]>([:])

    static func register(_ host: String, _ responses: [String: [Data]], hold: Hold?) {
        scripts.mutate { $0[host] = Script(responses: responses, hold: hold) }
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
        let next = Self.scripts.update { scripts -> (Data, Hold?)? in
            guard var script = scripts[host] else { return nil }
            script.receipts.append(receipt)
            defer { scripts[host] = script }
            guard method == "POST", url.scheme == "http", url.port == 8765,
                  url.query == nil, url.fragment == nil,
                  var pending = script.responses[url.path], !pending.isEmpty else { return nil }
            let reply = pending.removeFirst()
            script.responses[url.path] = pending
            return (reply, script.hold)
        }
        guard let (reply, hold) = next, let response = HTTPURLResponse(url: url, statusCode: 200,
            httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        if let hold, hold.path == url.path {
            hold.entered.set(true)
            let deadline = Date().addingTimeInterval(8)
            while !hold.release.value, Date() < deadline { Thread.sleep(forTimeInterval: 0.002) }
            if !hold.release.value {
                hold.expired.set(true)
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            if hold.failAfterRelease {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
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
        let liveKey: SendableBox<String>
    }

    private let key = "fixture-only-acp-key"
    private let prompt = "Read-only discussion; explain the existing behavior without edits."

    /// The primary is an unrelated, usable direct model. Only the specified
    /// non-direct role may invoke its injected synthetic HTTP client.
    private func makeFixture(_ route: Route, responseText: String, diagnosticEnabled: Bool = true,
        secondResponse: String? = nil, hold: NonDirectFixtureWire.Hold? = nil,
        agentMode: AgentMode = .plan) throws -> Fixture {
        let host = UUID().uuidString.lowercased() + ".role.invalid"
        let endpoint = "http://\(host):8765/v1"
        let endpointURL = try #require(URL(string: endpoint))
        let acpID = "original-acp-" + host
        let mimoID = "original-mimo-" + host
        let acp = CustomProvider(id: acpID, name: "Synthetic ACP", type: .acp,
            baseURL: endpoint, apiKey: "", isEnabled: true, models: ["original-acp-model"],
            acpEnabled: true, requiresAPIKey: false)
        let mimo = MimoProviderResponse(id: mimoID, name: "Synthetic MiMo",
            models: ["original-mimo-model": .init(id: "original-mimo-model")])
        let direct = LocalProviderConfig(id: "foreign-direct-" + host, kind: .strata,
            host: "127.0.0.1", port: 1, models: ["foreign-model"])
        let selected = ModelAssignment(providerID: route == .acp ? acpID : mimoID,
            modelID: "original-\(route.rawValue)-model")
        let primary = ModelAssignment(providerID: direct.id, modelID: direct.models[0])
        let config = ModelRoutingConfiguration(mode: .perRole,
            assignments: [.planning: selected], rolesUseTools: false)
        let syntheticKey = key
        let liveKey = SendableBox(syntheticKey)
        let defaults = TestDefaults("non-direct-role-boundary")
        let diagnostics = SendableBox<[String]>([])
        let context = RoleTransportContext(customProviders: [acp], localProviders: [direct],
            serverProviders: [mimo], serverConnected: true, serverPort: 8765, agentMode: agentMode,
            requestDomain: .init(defaults: defaults,
                credentialLookup: { $0.id == acpID ? liveKey.value : nil },
                diagnostics: .init(isEnabled: { diagnosticEnabled }, log: { line in diagnostics.mutate { $0.append(line) } })))
        let fallback = SendableBox(0)
        let factories = SendableBox(Factories())
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [NonDirectFixtureWire.self]
        let session = URLSession(configuration: sessionConfig)
        let replies = [responseText] + (secondResponse.map { [$0] } ?? [])
        if route == .acp {
            let encoded = try replies.map { text in
                try JSONSerialization.data(withJSONObject: [
                    "id": "fixture", "object": "chat.completion", "created": 1,
                    "model": selected.modelID, "choices": [[
                        "index": 0, "message": ["role": "assistant", "content": text], "finish_reason": "stop"
                    ]]
                ])
            }
            NonDirectFixtureWire.register(host, ["/v1/chat/completions": encoded], hold: hold)
        } else {
            var encoded: [String: [Data]] = ["/session": []]
            for (index, text) in replies.enumerated() {
                let id = index == 0 ? "fixture-ephemeral" : "fixture-ephemeral-\(index)"
                let created = Data(#"{"id":"\#(id)","slug":"","projectID":"","directory":"","title":"fixture","version":"1.0","time":{"created":1,"updated":1}}"#.utf8)
                encoded["/session", default: []].append(created)
                encoded["/session/\(id)/message"] = [try JSONSerialization.data(withJSONObject: [[
                    "info": ["role": "assistant", "id": "fixture-message"],
                    "parts": [["type": "text", "text": text]]
                ]])]
            }
            NonDirectFixtureWire.register(host, encoded, hold: hold)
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
            diagnostics: diagnostics, diagnosticEnabled: diagnosticEnabled, liveKey: liveKey)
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

    @MainActor
    private final class RegisteredPresenter: RoutedTurnPresenter {
        let db: DatabaseManager
        let context: RoleTransportContext
        var ownerAlive = true
        init(db: DatabaseManager, context: RoleTransportContext) { self.db = db; self.context = context }
        func showRouteProgress(role: ModelRole, assignment: ModelAssignment, messageID: String?) {}
        func appendRouteNotice(_ text: String, sessionID: String?) {}
        func startCorrectionMessage(sessionID: String?) -> String { "unexpected" }
        func markWriterTextOnly(messageID: String) {}
        func runWriter(target: RoutedToolTurnLogic.WriterTarget, text: String, messageID: String,
                       input: RoutedToolTurnInput) async -> String { "unexpected" }
        func finish(_ input: RoutedToolTurnInput, messageID: String, entries: [TurnRouteJournalEntry],
                    text: String?, writerAnswered: Bool) {}
        func isCapturedReaderCurrent(_ scope: CapturedRoutedReaderScope) -> Bool {
            ownerAlive && ((try? db.isRoutedProjectRegistryCurrent(scope.registry)) == true)
        }
        func isCapturedReaderDirectRouteCurrent(_ target: RotationTarget) -> Bool { false }
        func isCapturedReaderNonDirectRouteCurrent(_ target: CapturedRoutedNonDirectReaderRoute) -> Bool {
            target.matches(role: target.role, assignment: target.assignment, context: context)
                && target.connectionCurrent()
        }
    }

    private struct RegisteredBoundary {
        let presenter: RegisteredPresenter
        let connectionAlive: SendableBox<Bool>
        let boundary: RoutedToolTurnRunner.ReaderDispatchBoundary
        let sessionID: String
        let root: String
    }

    /// Actual stored owner/registry and actual production reader boundary;
    /// only the presenter connection lifecycle is synthetic.
    private func registeredBoundary(_ fixture: Fixture) throws -> RegisteredBoundary {
        let db = DatabaseManager.createInMemory()
        let root = "/synthetic-role-" + UUID().uuidString
        let chat = UUID().uuidString
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: chat, projectId: root, title: "Synthetic", directory: root)
        let generation = try #require(db.startupReadReceipt)
        let predecessor = try db.readOrdinaryHistoryScope(sessionID: chat, expectedDirectory: root, expectedGeneration: generation)
        let registry = try #require(try db.captureRoutedProjectRegistry(predecessor))
        let config = ModelRoutingConfiguration(mode: .perRole, assignments: [.planning: fixture.selected], rolesUseTools: true)
        let connectionAlive = SendableBox(true)
        let connection = CapturedRoutedServeConnection(port: 8765, current: { connectionAlive.value })
        let routes = CapturedRoutedWriterRoutes(configuration: config, primary: fixture.primary,
            context: fixture.context, serveConnection: connection)
        let decision = HarnessDecision(intent: .explain, profile: .minimal, modules: [], instructions: [],
            usesPlannerInstructions: false, source: .catalog, reason: "Synthetic", isGeneral: false, tools: [])
        let contract = TurnToolContract(decision: decision, message: prompt,
            route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: fixture.primary.modelID),
            agentMode: fixture.context.agentMode, profile: nil, size: .small, goal: false, all: false,
            plannerUnavailable: false, mcpTools: [])
        let instruction = TurnDelivery.Instruction(text: "Synthetic", decision: decision, blocks: [], contract: contract)
        let input = RoutedToolTurnInput(assistantID: UUID().uuidString, sendSessionID: chat, request: prompt,
            modelText: prompt, files: [], images: [], preparation: .init(modelText: prompt, status: .disabled),
            instruction: instruction, agentMode: fixture.context.agentMode, isProjectlessTurn: false, ordinaryPredecessorScope: predecessor,
            capturedReaderRegistry: registry, capturedRoleRoutes: routes)
        let snapshot = RoutedTurnSnapshot(configuration: config, primary: fixture.primary, context: fixture.context,
            availableModels: RoleTransportResolver.availableModels(context: fixture.context), visionSupport: [:],
            agentMode: fixture.context.agentMode, sessionID: chat, request: prompt, images: [])
        let presenter = RegisteredPresenter(db: db, context: fixture.context)
        let runner = RoutedToolTurnRunner(input: input, snapshot: snapshot, presenter: presenter)
        let scope = try #require(input.readerScope)
        let boundary = try runner.readerDispatchBoundary(role: .planning, assignment: fixture.selected,
            scope: scope, context: fixture.context)
        try #require(boundary.nonDirect != nil && boundary.target == nil && boundary.required
            && boundary.nonDirectAuthorization != nil && boundary.current())
        return .init(presenter: presenter, connectionAlive: connectionAlive, boundary: boundary, sessionID: chat, root: root)
    }

    @Test("Registered non-direct reader with revoked owner starts no physical request",
          arguments: Route.allCases)
    private func registeredOwnerBeforeDispatch(_ route: Route) async throws {
        let fixture = try makeFixture(route, responseText: "must not start")
        defer { finish(fixture) }
        let registered = try registeredBoundary(fixture)
        registered.presenter.ownerAlive = false
        do {
            _ = try await fixture.executor.send(role: .planning, assignment: fixture.selected, input: prompt,
                capturedNonDirectTarget: registered.boundary.nonDirect,
                authorizeNonDirectDispatch: registered.boundary.nonDirectAuthorization)
            Issue.record("Stale registered owner dispatched")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(NonDirectFixtureWire.receipts(fixture.host).isEmpty)
        #expect(fixture.factories.value.mimo == 0 && fixture.factories.value.acpURLs.isEmpty)
        registered.presenter.ownerAlive = true
        #expect(!registered.boundary.current(), "Observed revocation may not resurrect the old receipt")
    }

    private enum HeldStage: String, CaseIterable, Sendable {
        case acpReply, acpError, mimoCreate, mimoFinal, mimoFinalError
        var route: Route { self == .acpReply || self == .acpError ? .acp : .mimo }
        var path: String {
            switch self {
            case .acpReply, .acpError: return "/v1/chat/completions"
            case .mimoCreate: return "/session"
            case .mimoFinal, .mimoFinalError: return "/session/fixture-ephemeral/message"
            }
        }
        var expectedCount: Int { self == .mimoFinal || self == .mimoFinalError ? 2 : 1 }
        var fails: Bool { self == .acpError || self == .mimoFinalError }
        var deletesRegistry: Bool { self == .mimoFinal || self == .mimoFinalError }
    }

    @Test("Registered owner loss during actual ACP or MiMo response/error fences late result and retries",
          arguments: HeldStage.allCases)
    private func registeredOwnerDuringHeldResponse(_ stage: HeldStage) async throws {
        let hold = NonDirectFixtureWire.Hold(path: stage.path, failAfterRelease: stage.fails)
        let fixture = try makeFixture(stage.route, responseText: "late reply", hold: hold)
        defer { hold.release.set(true); finish(fixture) }
        let registered = try registeredBoundary(fixture)
        let task = Task { @MainActor in
            try await fixture.executor.send(role: .planning, assignment: fixture.selected, input: prompt,
                capturedNonDirectTarget: registered.boundary.nonDirect,
                authorizeNonDirectDispatch: registered.boundary.nonDirectAuthorization)
        }
        defer { task.cancel() }
        for _ in 0..<200 {
            if hold.entered.value { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(hold.entered.value)
        #expect(NonDirectFixtureWire.receipts(fixture.host).count == stage.expectedCount)
        if stage.deletesRegistry {
            try #require(try registered.presenter.db.deleteSession(id: registered.sessionID))
        } else if stage.route == .mimo {
            registered.connectionAlive.set(false) // same-port connection owner revoked
        } else {
            fixture.liveKey.set("changed-fixture-key")
        }
        hold.release.set(true)
        do {
            _ = try await task.value
            Issue.record("Stale registered role reply/error escaped the physical fence")
        } catch {
            #expect(error is CancellationError || error is DirectRouteInvalidated)
        }
        #expect(!hold.expired.value && NonDirectFixtureWire.receipts(fixture.host).count == stage.expectedCount)
        #expect(fixture.fallback.value == 0)
        registered.connectionAlive.set(true)
        fixture.liveKey.set(key)
        if stage.deletesRegistry {
            try registered.presenter.db.insertSession(id: registered.sessionID, projectId: registered.root,
                title: "Synthetic", directory: registered.root)
        }
        // Reuse of the same bytes/port/row ID cannot revive this observed-lost attempt.
        #expect(!registered.boundary.current())
        do {
            _ = try await fixture.executor.send(role: .planning, assignment: fixture.selected, input: prompt,
                capturedNonDirectTarget: registered.boundary.nonDirect,
                authorizeNonDirectDispatch: registered.boundary.nonDirectAuthorization)
            Issue.record("Stale registered receipt retried")
        } catch {
            #expect(error is CancellationError || error is DirectRouteInvalidated)
        }
        #expect(NonDirectFixtureWire.receipts(fixture.host).count == stage.expectedCount)
    }

    private enum NonPlan: String, CaseIterable, Sendable {
        case acpBuild, acpCompose, mimoBuild, mimoCompose
        var route: Route { self == .acpBuild || self == .acpCompose ? .acp : .mimo }
        var mode: AgentMode { self == .acpBuild || self == .mimoBuild ? .build : .compose }
    }

    @Test("Registered non-direct Build/Compose cannot dispatch a remote autonomous reader without a read-only server contract",
          arguments: NonPlan.allCases)
    private func registeredNonPlanDenial(_ scenario: NonPlan) async throws {
        let fixture = try makeFixture(scenario.route, responseText: "must not reach remote agent", agentMode: scenario.mode)
        defer { finish(fixture) }
        do {
            _ = try registeredBoundary(fixture)
            Issue.record("Non-Plan server-side reader obtained a local registration fence")
        } catch {
            #expect(error is DirectRouteInvalidated)
        }
        #expect(NonDirectFixtureWire.receipts(fixture.host).isEmpty && fixture.fallback.value == 0)
        #expect(fixture.factories.value.mimo == 0 && fixture.factories.value.acpURLs.isEmpty)
    }

    @Test("Original registered unguided role retains existing local read tool and sends only its own follow-up",
          arguments: Route.allCases)
    private func registeredOriginalRead(_ route: Route) async throws {
        let fence = String(repeating: "\u{0060}", count: 3)
        let tool = fence + "tool\n" + #"{"name":"read_file","args":{"path":"fixture.txt"}}"# + "\n" + fence
        let fixture = try makeFixture(route, responseText: tool, secondResponse: "completed read")
        defer { finish(fixture) }
        let registered = try registeredBoundary(fixture)
        let calls = SendableBox(0)
        let marker = "SYNTHETIC_REGISTERED_READER_RESULT"
        let result = try await RoleToolLoop(role: .planning, allowedTools: ["read_file"]).run(baseInput: prompt,
            send: { text in
                try await fixture.executor.send(role: .planning, assignment: fixture.selected, input: text,
                    capturedNonDirectTarget: registered.boundary.nonDirect,
                    authorizeNonDirectDispatch: registered.boundary.nonDirectAuthorization)
            }, execute: { call in
                #expect(registered.boundary.current())
                #expect(call.name == "read_file" && call.arguments["path"] == "fixture.txt")
                calls.mutate { $0 += 1 }
                return marker // Explicitly synthetic local read; no real file.
            })
        #expect(result.text == "completed read" && calls.value == 1 && fixture.fallback.value == 0)
        let wire = NonDirectFixtureWire.receipts(fixture.host)
        try #require(wire.count == (route == .acp ? 2 : 4))
        let last = try #require(wire.last)
        #expect(String(decoding: last.body, as: UTF8.self).contains(marker))
        #expect(String(decoding: last.body, as: UTF8.self).contains(fixture.selected.modelID))
        #expect(!String(decoding: last.body, as: UTF8.self).contains(fixture.primary.modelID))
        if route == .mimo {
            #expect(wire.map(\.url) == [
                "http://\(fixture.host):8765/session", "http://\(fixture.host):8765/session/fixture-ephemeral/message",
                "http://\(fixture.host):8765/session", "http://\(fixture.host):8765/session/fixture-ephemeral-1/message"
            ])
        }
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
